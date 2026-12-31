// Default application, the full "Open With" chooser, and showing link targets
// and containing folders from an administrator view, in the real BrowsePage.
#include <QApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlExpression>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <KApplicationTrader>
#include <KIO/ListJob>
#include <KIO/UDSEntry>
#include <KPluginMetaData>
#include <cstdio>
#include <functional>
#include <sys/stat.h>
#include <unistd.h>
#include "backend_test_types.h"

// As declared by Qt Test: queues an event like the platform plugins do.
Q_GUI_EXPORT void qt_handleMouseEvent(QWindow *window, const QPointF &local, const QPointF &global, Qt::MouseButtons state,
                                      Qt::MouseButton button, QEvent::Type type, Qt::KeyboardModifiers mods, int timestamp);

static void pause(int ms) {
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}
static void require(bool ok, const QString &message) {
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", qPrintable(message)); std::exit(1); }
}
static bool until(std::function<bool()> check, int timeout = 12000) {
    QElapsedTimer timer; timer.start();
    while (!check() && timer.elapsed() < timeout) pause(10);
    return check();
}
static QQuickItem *findView(QQuickItem *root, const QString &name) {
    if (root->objectName() == name) return root;
    for (auto child : root->childItems()) if (auto found = findView(child, name)) return found;
    return nullptr;
}
static void write(const QString &path, const QByteArray &content) {
    QFile file(path);
    require(file.open(QIODevice::WriteOnly) && file.write(content) == content.size(), "fixture " + path);
}
static QString admin(const QString &path) {
    QUrl url("admin:///"); url.setPath(path); return url.toString();
}

// KIO loads an admin: worker from the system folder only, and that one asks for
// a password. The test therefore delivers the rows the worker would send.
struct DirectoryModelTestAccess {
    static KIO::ListJob *listing(DirectoryModel *model) { return model->m_kioJob; }
    static KIO::ListJob *search(DirectoryModel *model) { return model->m_searchJob; }
};
// As the KIO file worker writes them (kio-admin passes them on unchanged): no
// URL, no local path, link targets as written. The other variant has both.
static void addRows(KIO::UDSEntryList &rows, const QString &folder, const QString &prefix, bool recursive) {
    const bool localPaths = qEnvironmentVariableIsSet("LURVIKO_TARGET_TEST_LOCAL_PATHS");
    for (const QString &name : QDir(folder).entryList(QDir::AllEntries | QDir::Hidden | QDir::System | QDir::NoDotAndDotDot)) {
        const QString path = folder + '/' + name;
        const QByteArray native = QFile::encodeName(path);
        struct stat st {};
        KIO::UDSEntry row;
        row.fastInsert(KIO::UDSEntry::UDS_NAME, prefix + name);
        require(::lstat(native.constData(), &st) == 0, "stat " + path);
        const bool link = S_ISLNK(st.st_mode);
        if (link) {
            char target[4096];
            const auto length = ::readlink(native.constData(), target, sizeof(target));
            row.fastInsert(KIO::UDSEntry::UDS_LINK_DEST, QFile::decodeName(QByteArray(target, length)));
            if (::stat(native.constData(), &st) != 0) st.st_mode = S_IFMT - 1;
        }
        row.fastInsert(KIO::UDSEntry::UDS_FILE_TYPE, st.st_mode & S_IFMT);
        if (localPaths) {
            row.fastInsert(KIO::UDSEntry::UDS_LOCAL_PATH, path);
            row.fastInsert(KIO::UDSEntry::UDS_URL, QUrl::fromLocalFile(path).toString());
        }
        rows << row;
        if (recursive && !link && S_ISDIR(st.st_mode)) addRows(rows, path, prefix + name + '/', true);
    }
}
static void deliverRows(DirectoryModel *model) {
    static QPointer<KIO::ListJob> delivered[2];
    KIO::ListJob *jobs[] = {DirectoryModelTestAccess::listing(model), DirectoryModelTestAccess::search(model)};
    for (int i = 0; i < 2; ++i) {
        if (!jobs[i] || jobs[i] == delivered[i] || jobs[i]->url().scheme() != "admin") continue;
        delivered[i] = jobs[i];
        KIO::UDSEntryList rows;
        addRows(rows, QDir::cleanPath(jobs[i]->url().path()), {}, i == 1);
        emit jobs[i]->entries(jobs[i], rows);
    }
}

static void testDefaultApplication(const QString &base) {
    const QString movie = base + "/movie.mp4";
    write(movie, "not a real movie");
    OpenWithModel model;
    QStringList errors;
    QObject::connect(&model, &OpenWithModel::error, [&](const QString &text) { errors << text; });
    model.setContext(QUrl::fromLocalFile(movie).toString(), "video/mp4");
    require(model.defaultDesktopEntry() == "lurviko-a-player", "initial default: " + model.defaultDesktopEntry());
    require(model.setDefaultApplication("lurviko-z-player"), "default application is accepted");
    OpenWithModel other;
    other.setContext(QUrl::fromLocalFile(movie).toString(), "video/mp4");
    require(other.defaultDesktopEntry() == "lurviko-z-player" && other.defaultApplicationName() == "Lurviko Z Player",
            "the new default is used everywhere at once");
    // The old video/x-m4v entry of the same type must not win after the
    // service cache was rebuilt. The model stops overriding it by then.
    pause(6000);
    const auto effective = KApplicationTrader::preferredService("video/mp4");
    require(effective && effective->desktopEntryName() == "lurviko-z-player",
            "system default after the rebuild: " + (effective ? effective->desktopEntryName() : QString("none")));
    other.refresh();
    require(other.defaultDesktopEntry() == "lurviko-z-player", "the new default stays");
    require(errors.isEmpty(), "no error is reported: " + errors.join(' '));

    // KIO may only know a generic type; the detected one must be changed.
    const QString text = base + "/generic.txt";
    write(text, "text\n");
    model.setContext(QUrl::fromLocalFile(text).toString(), "application/octet-stream");
    require(model.setDefaultApplication("lurviko-z-player"), "default for a detected type is accepted");
    pause(6000);
    const auto textDefault = KApplicationTrader::preferredService("text/plain");
    require(textDefault && textDefault->desktopEntryName() == "lurviko-z-player", "detected type gets the default");
    std::fprintf(stderr, "PASS: the default application changes at once and survives old aliases\n");
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setOrganizationName("Lurviko-QA"); app.setApplicationName("Targets");
    QQuickStyle::setStyle("Basic");
    const QString root = QString::fromLocal8Bit(qgetenv("LURVIKO_TARGET_TEST_ROOT"));
    // Never reach the real kio-admin: it would ask the desktop for a password.
    const QString worker = KPluginMetaData::findPluginById("kf6/kio", "admin").fileName();
    require(worker.startsWith(root + '/'), "kio-admin is out of reach, not " + worker);
    // REGISTER_BACKEND_TYPES
    const QString base = root + "/fixture";
    const QString links = base + "/links", data = base + "/data";
    if (!QFile::exists(links)) {
        QDir().mkpath(links); QDir().mkpath(data);
        write(data + "/real #1 100%.txt", "real\n");
        write(data + "/plain.txt", "plain\n");
        write(data + "/peer.txt", "peer\n");
        write(links + "/readme-unique.txt", "readme\n");
        const auto native = [](const QString &path) { return QFile::encodeName(path); };
        require(::symlink("../data/real #1 100%.txt", native(links + "/relative.txt")) == 0
                && ::symlink(native(data + "/plain.txt"), native(links + "/absolute.txt")) == 0
                && ::symlink("../data", native(links + "/folder-link")) == 0
                && ::symlink("../missing.txt", native(links + "/broken.txt")) == 0
                && ::link(native(data + "/peer.txt"), native(links + "/hard.txt")) == 0, "link fixtures");
    }
    // "sftp://user@127.0.0.1:port" of the runner's private SSH server.
    const QString server = qEnvironmentVariable("LURVIKO_TARGET_TEST_SFTP");
    if (server.isEmpty() && !qEnvironmentVariableIsSet("LURVIKO_TARGET_TEST_LOCAL_PATHS"))
        testDefaultApplication(base);

    QObject toast;
    QQmlApplicationEngine engine;
    engine.addImageProvider("gfilethumb", new ThumbnailProvider);
    engine.addImageProvider("systemicon", new SystemIconProvider);
    engine.addImageProvider("bundledicon", new BundledIconProvider);
    engine.addImageProvider("folderart", new FolderIconProvider);
    engine.addImageProvider("fileart", new ArtworkIconProvider);
    engine.rootContext()->setContextProperty("fixturePath", links);
    engine.rootContext()->setContextProperty("toastProbe", &toast);
    engine.loadData(R"qml(
import QtQuick
import QtQuick.Controls
import Lurviko.App
import Lurviko.Backend
ApplicationWindow {
    width: 1300; height: 800; visible: true
    LanguageManager {id: language}
    FavoritesModel {id: favorites}
    QuickAccessModel {id: quickAccess}
    AdminEditManager {id: admin}
    QtObject {id: auth; property string googleAccessToken: ""; property string oneDriveAccessToken: ""}
    QtObject {id: prefs}
    QtObject {id: google}
    QtObject {id: one}
    MusicPlayer {id: music; lang: language; opened: false; panelVisible: false}
    BrowsePage {
        objectName: "page"; anchors.fill: parent; lang: language
        contentIndexModel: null; musicPlayer: music; favoritesModel: favorites; quickAccessModel: quickAccess
        adminEditor: admin; cloudAuth: auth; cloudIntegrationPreferences: prefs
        googleDrive: google; oneDrive: one; initialLocation: fixturePath
    }
}
)qml");
    require(!engine.rootObjects().isEmpty(), "BrowsePage loads");
    auto window = qobject_cast<QQuickWindow *>(engine.rootObjects()[0]);
    pause(400);
    auto page = findView(window->contentItem(), "page");
    require(page, "page exists");
    auto pane = qobject_cast<QQuickItem *>(page->property("activePane").value<QObject *>());
    require(pane, "active pane exists");
    DirectoryModel *directory = nullptr;
    for (auto candidate : page->findChildren<DirectoryModel *>())
        if (candidate->location() == QUrl::fromLocalFile(links).toString()) directory = candidate;
    require(directory, "directory model exists");
    // Queued: before KIO starts the job and rejects it, after it was created.
    QObject::connect(directory, &DirectoryModel::loadingChanged, directory, [directory] { deliverRows(directory); },
                     Qt::QueuedConnection);
    auto context = qmlContext(directory);
    auto evaluate = [&](const QString &source) {
        QQmlExpression expression(context, pane, source);
        const QVariant value = expression.evaluate();
        require(!expression.hasError(), source + ": " + expression.error().toString());
        deliverRows(directory);
        return value;
    };
    auto state = [&] {
        return directory->location() + " selected=" + pane->property("selectedUrl").toString()
            + ' ' + directory->errorString();
    };
    auto go = [&](const QString &location) {
        evaluate("navigateTo('" + location + "')");
        const bool opened = until([&] { return directory->location() == location && !directory->loading() && directory->rowCount() > 0; });
        require(opened, "opens " + location + ", is " + state());
        pause(100);
    };
    auto select = [&](const QString &url) {
        const int index = directory->indexOfUrl(url);
        require(index >= 0, "listed: " + url);
        require(QMetaObject::invokeMethod(pane, "selectIndex", Q_ARG(QVariant, QVariant(index)), Q_ARG(QVariant, QVariant(0))),
                "selects " + url);
        require(pane->property("selectedUrl").toString() == url, "selected " + url + ", is " + state());
    };
    auto shows = [&](const QString &folder, const QString &file, const QString &what) {
        const bool shown = until([&] { return directory->location() == folder && pane->property("selectedUrl").toString() == file; });
        require(shown, what + ": expected " + folder + " selected=" + file + ", is " + state());
    };

    if (!server.isEmpty()) {
        const auto remote = [&](const QString &path) { QUrl url(server); url.setPath(path); return url.toString(); };
        // An address without a folder opens the home folder. Its rows, the
        // address and the history have to name that folder.
        const QString home = remote(links);
        evaluate("navigateTo('" + server + "')");
        require(until([&] { return directory->location() == home && !directory->loading() && directory->rowCount() > 0; }),
                "the home folder replaces the bare address: " + state());
        select(remote(links + "/readme-unique.txt"));
        const auto tab = [&] { return page->property("tabs").toList().at(page->property("currentTab").toInt()).toMap(); };
        require(tab().value("location").toString() == home && tab().value("back").toList().size() == 1,
                "the bare address is not a history step: " + tab().value("back").toStringList().join(' '));
        require(QMetaObject::invokeMethod(page, "goBack", Q_ARG(QVariant, QVariant())), "goes back");
        require(until([&] { return QUrl(directory->location()).isLocalFile() || directory->location() == links; }), "back leaves the server: " + state());
        require(QMetaObject::invokeMethod(page, "goForward"), "goes forward");
        require(until([&] { return directory->location() == home && !directory->loading() && directory->rowCount() > 0; }), "forward: " + state());

        QObject::connect(directory, &DirectoryModel::errorStringChanged, directory, [directory] {
            if (!directory->errorString().isEmpty()) std::fprintf(stderr, "listing: %s\n", qPrintable(directory->errorString()));
        });
        evaluate("root.requestToast.connect(message => toastProbe.objectName = message)");
        const QList<std::pair<QString, QString>> remoteCases{
            {"relative.txt", data + "/real #1 100%.txt"}, {"absolute.txt", data + "/plain.txt"}, {"folder-link", data}};
        for (const auto &[name, target] : remoteCases) {
            const QString parent = QFileInfo(target).path();
            go(home);
            select(remote(links + '/' + name));
            require(pane->property("selectedLinkType").toString() == "symlink", name + " is a link on the server");
            evaluate("showSelectedLinkTarget(false)");
            shows(remote(parent), remote(target), name + " target on the server");
            go(home);
            select(remote(links + '/' + name));
            const int tabs = page->property("tabs").toList().size();
            evaluate("showSelectedLinkTarget(true)");
            require(until([&] { return page->property("tabs").toList().size() == tabs + 1; }), name + " opens a new tab");
            const auto opened = page->property("tabs").toList().last().toMap();
            require(opened.value("location").toString() == remote(parent) && opened.value("revealAnchorUrl").toString() == remote(target),
                    name + " new tab: " + opened.value("location").toString());
            if (page->property("currentTab").toInt() == tabs)
                shows(remote(parent), remote(target), name + " target in the new tab");
        }
        go(home);
        require(QMetaObject::invokeMethod(pane, "navigateUp"), "goes up");
        shows(remote(base), home, "Up on the server selects the folder it left");
        go(home);
        select(remote(links + "/broken.txt"));
        evaluate("showSelectedLinkTarget(false)");
        require(until([&] { return toast.objectName() == "Target not found." || toast.objectName() == "Hedef bulunamadı."; }),
                "a missing target on the server is reported: " + toast.objectName());
        require(directory->location() == home, "a missing target keeps the folder: " + state());
        std::fprintf(stderr, "PASS: SFTP links and home folder stay on the server\n");
        return 0;
    }

    // Every kind of link, in the same tab and in a new one.
    const QList<std::pair<QString, QString>> cases{
        {"relative.txt", data + "/real #1 100%.txt"}, {"absolute.txt", data + "/plain.txt"},
        {"folder-link", data}, {"hard.txt", data + "/peer.txt"}};
    for (const auto &[name, target] : cases) {
        const QString parent = QFileInfo(target).path();
        go(admin(links));
        select(admin(links + '/' + name));
        require(pane->property("selectedLinkType").toString() == (name == "hard.txt" ? "hardlink" : "symlink"),
                name + " is recognized as a link");
        evaluate("showSelectedLinkTarget(false)");
        shows(admin(parent), admin(target), name + " target");

        go(admin(links));
        select(admin(links + '/' + name));
        const int tabs = page->property("tabs").toList().size();
        evaluate("showSelectedLinkTarget(true)");
        require(until([&] { return page->property("tabs").toList().size() == tabs + 1; }), name + " opens a new tab");
        const auto tab = page->property("tabs").toList().last().toMap();
        require(tab.value("location").toString() == admin(parent) && tab.value("revealAnchorUrl").toString() == admin(target),
                name + " new tab: " + tab.value("location").toString() + ' ' + tab.value("revealAnchorUrl").toString());
        if (page->property("currentTab").toInt() == tabs)
            shows(admin(parent), admin(target), name + " target in the new tab");
    }
    go(admin(links));
    select(admin(links + "/broken.txt"));
    evaluate("root.requestToast.connect(message => toastProbe.objectName = message)");
    evaluate("showSelectedLinkTarget(false)");
    pause(200);
    require(directory->location() == admin(links) && (toast.objectName() == "Target not found." || toast.objectName() == "Hedef bulunamadı."), "a missing target is still reported");
    std::fprintf(stderr, "PASS: link targets stay in the administrator view\n");

    // Containing folder of a search result.
    for (const bool newTab : {false, true}) {
        go(admin(base));
        directory->search("readme-unique");
        deliverRows(directory);
        const QString file = admin(links + "/readme-unique.txt");
        const bool found = until([&] { return !directory->loading() && directory->indexOfUrl(file) >= 0; });
        require(found, "administrator search finds the file as admin: " + state());
        select(file);
        const int tabs = page->property("tabs").toList().size();
        evaluate(newTab ? "openSelectedContainingFolder(true)" : "openSelectedContainingFolder(false)");
        if (newTab) {
            require(until([&] { return page->property("tabs").toList().size() == tabs + 1; }), "containing folder opens a new tab");
            require(page->property("tabs").toList().last().toMap().value("location").toString() == admin(links),
                    "containing folder tab keeps administrator rights");
            if (page->property("currentTab").toInt() == tabs)
                shows(admin(links), file, "containing folder in the new tab");
        } else {
            shows(admin(links), file, "containing folder");
        }
        directory->clearSearch();
    }
    std::fprintf(stderr, "PASS: containing folders stay in the administrator view\n");

    // Ordinary folders are not switched to administrator access.
    const auto local = [](const QString &path) { return QUrl::fromLocalFile(path).toString(); };
    evaluate("navigateTo('" + local(links) + "')");
    const bool localOpened = until([&] { return directory->location() == local(links) && !directory->loading()
        && directory->indexOfUrl(local(links + "/relative.txt")) >= 0; });
    require(localOpened, "local folder opens, is " + state());
    for (const auto &[name, target] : cases) {
        const auto info = evaluate("fileOps.navigationTarget(directory.itemAt(directory.indexOfUrl('" + local(links + '/' + name)
                                   + "')).linkTarget || '" + target + "', '" + links + '/' + name + "')").toMap();
        require(info.value("itemUrl").toString() == local(target) && info.value("exists").toBool(), "local target of " + name);
    }

    // "More…" lists every installed application, not only matching ones.
    select(local(links + "/readme-unique.txt"));
    evaluate("openWithDialogForSelection()");
    auto popup = evaluate("openWithPopup").value<QObject *>();
    require(until([&] { return popup->property("opened").toBool(); }), "chooser opens");
    auto names = [&] { return evaluate("openWithPopup.choices.map(row => row.name).join('|')").toString().split('|'); };
    require(names().contains("recommended") && names().contains("all") && names().contains("Lurviko Ünrelated Tool"),
            "chooser contains unrelated applications: " + names().join('|'));
    require(names().indexOf("Lurviko Z Player") < names().indexOf("all"), "matching applications come first");
    require(!names().contains("Lurviko Hidden Tool"), "hidden applications are not offered");
    require(evaluate("openWithFilter.activeFocus").toBool(), "typing filters immediately");
    evaluate("openWithFilter.text = 'UNRELATED'; openWithPopup.reload()");
    require(names() == QStringList({"all", "Lurviko Ünrelated Tool"}), "filter: " + names().join('|'));
    const QString shot = qEnvironmentVariable("LURVIKO_TARGET_TEST_SCREENSHOT");
    if (!shot.isEmpty()) {
        pause(300); window->grabWindow().save(shot + "-filter.png");
        evaluate("openWithFilter.text = ''; openWithPopup.reload()");
        pause(500); window->grabWindow().save(shot + "-all.png");
        evaluate("openWithFilter.text = 'unrelated'; openWithPopup.reload()");
    }
    evaluate("openWithPopup.launchFirst()");
    const QString opened = root + "/opened";
    require(until([&] { return QFile::exists(opened) && QFileInfo(opened).size() > 0; }), "chosen application starts");
    QFile result(opened);
    require(result.open(QIODevice::ReadOnly) && QString::fromLocal8Bit(result.readAll()).trimmed() == links + "/readme-unique.txt",
            "chosen application receives the file");
    result.remove();
    std::fprintf(stderr, "PASS: Open With offers and starts any installed application\n");

    // Toolbar shortcuts for sharing. Only the stand-in programs are started.
    const auto sent = [&](const QString &program) {
        const QString path = root + '/' + program + ".sent";
        require(until([&] { return QFile::exists(path); }), program + " is started");
        QFile file(path);
        require(file.open(QIODevice::ReadOnly), path);
        const QStringList arguments = QString::fromLocal8Bit(file.readAll()).trimmed().split('\n');
        file.remove();
        return arguments;
    };
    const auto button = [&](const char *name) {
        auto found = findView(window->contentItem(), QString("command_share_") + name);
        require(found, QString(name) + " button exists");
        return found;
    };
    // Through Qt's own input queue: hand-made events miss the press position
    // that drag handlers of the file cards below an open menu compare with.
    const auto press = [&](QQuickItem *target) {
        require(target->isVisible() && target->isEnabled(), target->objectName() + " is usable");
        const QPointF position = target->mapToScene(QPointF(target->width() / 2, target->height() / 2));
        const QPointF global = window->mapToGlobal(position);
        static int time = 1000;
        qt_handleMouseEvent(window, position, global, Qt::NoButton, Qt::NoButton, QEvent::MouseMove, Qt::NoModifier, time += 600);
        pause(20);
        qt_handleMouseEvent(window, position, global, Qt::LeftButton, Qt::LeftButton, QEvent::MouseButtonPress, Qt::NoModifier, time += 20);
        pause(90);
        qt_handleMouseEvent(window, position, global, Qt::NoButton, Qt::LeftButton, QEvent::MouseButtonRelease, Qt::NoModifier, time += 90);
        pause(300);
    };
    require(until([&] { return !popup->property("visible").toBool(); }), "chooser closes");
    auto phone = button("kdeconnect"), bluetooth = button("bluetooth"), email = button("email");
    const QString file = links + "/readme-unique.txt";
    evaluate("clearSelection()");
    require(phone->isVisible() && email->isVisible() && !phone->isEnabled() && !email->isEnabled() && !bluetooth->isEnabled(),
            "share buttons wait for a selection");
    select(local(links + "/folder-link"));
    require(phone->isEnabled() && !email->isEnabled() && !bluetooth->isEnabled(), "folders go to KDE Connect only");
    select(local(file));
    press(email);
    require(sent("xdg-email") == QStringList({"--attach", file}), "email receives the selected file");
    if (bluetooth->isVisible()) { // needs a Bluetooth adapter
        press(bluetooth);
        if (qEnvironmentVariableIsSet("LURVIKO_TARGET_TEST_OBEX"))
            require(sent("bluedevil-sendfile") == QStringList({"--files", file}), "Bluetooth receives the selected file");
        else
            require(toast.objectName().contains("bluez-obex") && !QFile::exists(root + "/bluedevil-sendfile.sent"),
                    "a missing OBEX service is explained: " + toast.objectName());
    }
    auto fileOperations = pane->property("fileOperations").value<QObject *>();
    require(until([&] { return fileOperations->property("kdeConnectDevices").toList().size() == 1; }), "device is discovered");
    press(phone);
    auto menu = page->findChild<QObject *>("toolbarKdeConnectMenu");
    require(menu && until([&] { return menu->property("opened").toBool(); }), "device menu opens");
    if (!shot.isEmpty()) window->grabWindow().save(shot + "-share.png");
    QQuickItem *entry = nullptr;
    require(QMetaObject::invokeMethod(menu, "itemAt", Q_RETURN_ARG(QQuickItem *, entry), Q_ARG(int, 0)) && entry
            && entry->property("text").toString().contains("Test Phone"), "device is listed");
    press(entry);
    require(sent("kdeconnect-cli") == QStringList({"--device", "device1", "--share", file}), "KDE Connect receives the selected file");
    press(phone); require(menu->property("opened").toBool(), "device menu opens again");
    press(phone); require(until([&] { return !menu->property("visible").toBool(); }), "second click closes the device menu");
    // Without enough room the buttons give way instead of squeezing the bar.
    auto bar = findView(window->contentItem(), "browserCommandBar");
    auto controls = findView(window->contentItem(), "browserCommandControls");
    for (const int width : {1000, 800, 784, 770, 700}) {
        window->setWidth(width);
        pause(300);
        require(phone->isVisible() == (bar->width() >= 760) && email->isVisible() == phone->isVisible(),
                QString("share buttons at %1").arg(bar->width()));
        require(controls->implicitWidth() <= controls->width() + 0.5,
                QString("toolbar fits at %1: needs %2 of %3").arg(bar->width()).arg(controls->implicitWidth()).arg(controls->width()));
        if (!shot.isEmpty()) window->grabWindow().save(shot + QString("-bar-%1.png").arg(width));
    }
    std::fprintf(stderr, "PASS: toolbar share buttons send the selection\n");
}
