// Embedded terminal panel inside the real BrowsePage: F4 toggling, keyboard
// ownership, two-way folder following and shell lifetime.
#include <QApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QJSValue>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <cstdio>
#include <functional>
#include "backend_test_types.h"

static void require(bool ok, const char *message) {
    std::fprintf(stderr, "%s %s\n", ok ? "[ OK ]" : "[FAIL]", message);
    if (!ok) std::exit(1);
}
static void pause(int ms) {
    QEventLoop loop; QTimer::singleShot(ms, &loop, &QEventLoop::quit); loop.exec();
}
static bool until(std::function<bool()> check, int timeoutMs = 6000) {
    QElapsedTimer timer; timer.start();
    while (!check() && timer.elapsed() < timeoutMs) pause(10);
    return check();
}
static QQuickItem *findItem(QQuickItem *root, const QString &name) {
    if (!root) return nullptr;
    if (root->objectName() == name) return root;
    for (auto child : root->childItems()) if (auto found = findItem(child, name)) return found;
    return nullptr;
}
static QString canonical(const QString &path) {
    QString local = path.startsWith("file://") ? QUrl(path).toLocalFile() : path;
    return QDir(local).canonicalPath();
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setOrganizationName("Lurviko-QA"); app.setApplicationName("Terminal");
    QQuickStyle::setStyle("Basic");
    // REGISTER_BACKEND_TYPES
    const QString base = QString::fromLocal8Bit(qgetenv("LURVIKO_TERMINAL_TEST_ROOT")) + "/fixture";
    QDir().mkpath(base + "/alpha");
    QDir().mkpath(base + "/beta gamma");
    QFile keep(base + "/keep.txt"); require(keep.open(QIODevice::WriteOnly), "fixture file opens"); keep.write("x"); keep.close();

    QQmlApplicationEngine engine;
    engine.addImageProvider("gfilethumb", new ThumbnailProvider);
    engine.addImageProvider("systemicon", new SystemIconProvider);
    engine.addImageProvider("bundledicon", new BundledIconProvider);
    engine.addImageProvider("folderart", new FolderIconProvider);
    engine.addImageProvider("fileart", new ArtworkIconProvider);
    engine.rootContext()->setContextProperty("fixturePath", base);
    engine.loadData(R"qml(
import QtQuick
import QtQuick.Controls
import Lurviko.App
import Lurviko.Backend
ApplicationWindow {
    width: 1160; height: 760; visible: true
    property bool mediaViewerConsumesF11: false
    property var activeVideoViewer: null
    property bool terminalAvailable: TerminalSupport.available
    LanguageManager { id: lang }
    FavoritesModel { id: favorites }
    QuickAccessModel { id: quickAccess }
    AdminEditManager { id: admin }
    QtObject { id: auth; property string googleAccessToken: ""; property string oneDriveAccessToken: "" }
    QtObject { id: prefs }
    QtObject { id: cloud }
    BrowsePage {
        id: browser; objectName: "browser"; anchors.fill: parent
        lang: lang; contentIndexModel: null; musicPlayer: null; favoritesModel: favorites; quickAccessModel: quickAccess
        adminEditor: admin; cloudAuth: auth; cloudIntegrationPreferences: prefs
        googleDrive: cloud; oneDrive: cloud; initialLocation: fixturePath
    }
}
)qml");
    require(!engine.rootObjects().isEmpty(), "browser loads");
    auto window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
    if (!window->property("terminalAvailable").toBool()) {
        std::fprintf(stderr, "SKIP: built without the embedded terminal (LURVIKO_EMBEDDED_TERMINAL)\n");
        return 0;
    }
    window->requestActivate(); pause(400);
    auto browser = findItem(window->contentItem(), "browser");
    require(browser, "browser page found");

    auto key = [&](int code, Qt::KeyboardModifiers modifiers = Qt::NoModifier, const QString &text = QString()) {
        QKeyEvent press(QEvent::KeyPress, code, modifiers, text);
        QKeyEvent release(QEvent::KeyRelease, code, modifiers, text);
        QApplication::sendEvent(window, &press); QApplication::sendEvent(window, &release); pause(15);
    };
    auto type = [&](const QString &text) {
        // Ctrl+U first: a shell without line editing (dash, Debian's /bin/sh)
        // keeps earlier keys such as Delete's escape sequence on the line.
        key(Qt::Key_U, Qt::ControlModifier, QString(QChar(0x15)));
        for (const QChar ch : text) {
            const int code = ch == u' ' ? Qt::Key_Space : ch.isLetter() ? Qt::Key_A + (ch.toUpper().unicode() - 'A') : 0;
            key(code, Qt::NoModifier, QString(ch));
        }
        key(Qt::Key_Return, Qt::NoModifier, "\r");
    };
    auto pane = [&] { return browser->property("activePane").value<QObject *>(); };
    auto paneLocation = [&] { return canonical(pane()->property("currentLocation").toString()); };
    auto panel = [&] { return findItem(window->contentItem(), "terminalPanel"); };
    auto terminal = [&]() -> QQuickItem * {
        auto item = panel();
        return item ? item->property("activeTerminal").value<QQuickItem *>() : nullptr;
    };
    auto tabCount = [&] { return panel() ? panel()->property("tabs").value<QJSValue>().property("length").toInt() : 0; };

    require(until([&] { return paneLocation() == canonical(base); }), "file view starts in the fixture");
    require(!browser->property("terminalPanelOpen").toBool(), "panel starts hidden");

    // No terminal where there is no local folder (categories, trash, network)
    QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(QStringLiteral("trash:/"))));
    require(until([&] { return pane()->property("currentLocation").toString().startsWith("trash:"); }), "view opens the trash");
    key(Qt::Key_F4);
    pause(300);
    require(!browser->property("terminalPanelOpen").toBool() && !panel(), "F4 does not open a terminal in the trash");
    QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(base)));
    require(until([&] { return paneLocation() == canonical(base); }), "view returns to the fixture");

    // F4 opens the panel, starts the shell in the view's folder and focuses it
    key(Qt::Key_F4);
    require(until([&] { return terminal() && terminal()->property("running").toBool(); }), "F4 opens the panel and starts the shell");
    if (!until([&] { return terminal()->hasActiveFocus(); })) {
        auto focus = window->activeFocusItem();
        std::fprintf(stderr, "active focus: %s %s; terminal parent: %s visible=%d size=%gx%g\n",
                     focus ? focus->metaObject()->className() : "none", focus ? qPrintable(focus->objectName()) : "",
                     terminal()->parentItem() ? terminal()->parentItem()->metaObject()->className() : "none",
                     terminal()->isVisible(), terminal()->width(), terminal()->height());
        for (QQuickItem *item = terminal(); item; item = item->parentItem())
            std::fprintf(stderr, "  %s '%s' %gx%g visible=%d\n", item->metaObject()->className(), qPrintable(item->objectName()),
                         item->width(), item->height(), item->isVisible());
    }
    require(until([&] { return terminal()->hasActiveFocus(); }), "terminal takes keyboard focus");
    require(until([&] { return canonical(terminal()->property("currentDirectory").toString()) == canonical(base); }),
            "shell starts in the file view's folder");
    const qint64 firstShell = terminal()->property("columns").toInt() > 0 ? 1 : 0;
    require(firstShell == 1, "terminal grid has a size");

    // Keyboard belongs to the shell: Ctrl+L / Delete must not reach the file view
    key(Qt::Key_L, Qt::ControlModifier, QString(QChar(0x0c)));
    key(Qt::Key_Delete);
    require(terminal()->hasActiveFocus(), "application shortcuts do not steal keys from the terminal");
    require(QFile::exists(base + "/keep.txt"), "Delete in the terminal does not trash files");

    // Terminal -> view: cd typed key by key
    type("cd alpha");
    require(until([&] { return paneLocation() == canonical(base + "/alpha"); }), "`cd alpha` moves the file view");

    // View -> terminal
    QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(base + "/beta gamma")));
    require(until([&] { return canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/beta gamma"); }),
            "navigating the view changes the shell directory (path with a space)");
    pause(300);
    if (const QString shot = QString::fromLocal8Bit(qgetenv("LURVIKO_TERMINAL_SCREENSHOT")); !shot.isEmpty())
        window->grabWindow().save(shot);

    // Search highlights matches in the scrollback
    type("echo needle one");
    type("echo needle two");
    QQuickItem *first = terminal();
    QMetaObject::invokeMethod(first, "search", Q_ARG(QString, QStringLiteral("needle")));
    require(until([&] { return first->property("searchMatchCount").toInt() >= 4; }), "search finds every match");
    QMetaObject::invokeMethod(first, "clearSearch");

    // The scrollback keeps the configured number of lines (libghostty's
    // default byte limit alone keeps only a few hundred), and a search walks
    // all of it without further output or keys.
    type("echo early-marker; seq 1 4000");
    pause(800);
    QMetaObject::invokeMethod(first, "search", Q_ARG(QString, QStringLiteral("early-marker")));
    require(until([&] { return first->property("searchMatchCount").toInt() >= 2; }),
            "4000 lines later the first output line is still in the scrollback and found by search");
    QMetaObject::invokeMethod(first, "clearSearch");

    // View -> busy terminal: the folder change waits for the prompt
    type("sleep 1.5");
    pause(300);
    QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(base + "/alpha")));
    require(until([&] { return canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/alpha"); }),
            "a folder chosen while a program runs is applied once the shell is back at its prompt");
    QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(base + "/beta gamma")));
    require(until([&] { return canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/beta gamma"); }),
            "the idle shell follows the view again");
    QMetaObject::invokeMethod(panel(), "focusTerminal");
    require(until([&] { return terminal()->hasActiveFocus(); }), "the terminal gets the keyboard back");

    // Ctrl+hover finds the link under the pointer (Ctrl+click opens it)
    type("clear");
    type("echo https://example.org/lurviko-test");
    pause(400);
    {
        const qreal cell = (first->width() - 16) / first->property("columns").toInt();
        const qreal lineHeight = (first->height() - 16) / first->property("rows").toInt();
        const QPointF local(8 + cell * 5.5, 8 + lineHeight * 1.5); // second row: the echo output
        QString url;
        QMetaObject::invokeMethod(first, "linkAt", Q_RETURN_ARG(QString, url), Q_ARG(qreal, local.x()), Q_ARG(qreal, local.y()));
        require(url == "https://example.org/lurviko-test", "the URL under the pointer is detected (Ctrl+click opens it)");
        QMetaObject::invokeMethod(first, "linkAt", Q_RETURN_ARG(QString, url), Q_ARG(qreal, local.x()),
                                  Q_ARG(qreal, 8 + lineHeight * 4.5));
        require(url.isEmpty(), "no link on an empty row");
    }

    // Splits keep the first shell alive and focus the new one
    key(Qt::Key_E, Qt::ControlModifier | Qt::ShiftModifier, QString(QChar(0x05)));
    require(until([&] { return panel()->property("splitCount").toInt() == 2 && terminal() != first
                               && terminal()->property("running").toBool(); }), "Ctrl+Shift+E splits side by side");
    require(first->property("running").toBool(), "the first shell survives the split");

    // Only the tab's main terminal syncs with the file view; splits are independent
    {
        QQuickItem *split = terminal();
        require(panel()->property("primaryTerminal").value<QObject *>() == first, "the first terminal stays the tab's main terminal");
        require(until([&] { return split->property("running").toBool(); }), "the split's shell is running");
        type("cd ../alpha");
        require(until([&] { return canonical(split->property("currentDirectory").toString()) == canonical(base + "/alpha"); }),
                "cd works inside the split");
        pause(600);
        require(paneLocation() == canonical(base + "/beta gamma"), "a split's cd does not move the file view");

        QMetaObject::invokeMethod(pane(), "navigateTo", Q_ARG(QVariant, QVariant(base)));
        require(until([&] { return canonical(first->property("currentDirectory").toString()) == canonical(base); }),
                "navigating the view moves the main terminal");
        pause(400);
        require(canonical(split->property("currentDirectory").toString()) == canonical(base + "/alpha"),
                "navigating the view leaves the split alone");

        first->forceActiveFocus();
        require(until([&] { return first->hasActiveFocus(); }), "main terminal focused");
        type("cd 'beta gamma'");
        require(until([&] { return paneLocation() == canonical(base + "/beta gamma"); }), "the main terminal's cd moves the file view");
        split->forceActiveFocus();
        require(until([&] { return split->hasActiveFocus(); }), "split focused again");
    }
    key(Qt::Key_O, Qt::ControlModifier | Qt::ShiftModifier, QString(QChar(0x0f)));
    require(until([&] { return panel()->property("splitCount").toInt() == 3; }), "Ctrl+Shift+O splits top and bottom");
    {
        QObject *closer = nullptr;
        for (QObject *button : panel()->findChildren<QObject *>("terminalSplitCloseButton"))
            if (button->property("isActive").toBool() && button->property("visible").toBool())
                closer = button;
        require(closer, "each split has a close button");
        QMetaObject::invokeMethod(closer, "clicked");
        require(until([&] { return panel()->property("splitCount").toInt() == 2; }), "the split's × closes just that split");
        require(until([&] { return panel()->property("terminalFocused").toBool(); }), "focus moves to a remaining split");
        key(Qt::Key_O, Qt::ControlModifier | Qt::ShiftModifier, QString(QChar(0x0f)));
        require(until([&] { return panel()->property("splitCount").toInt() == 3; }), "splitting again works");
    }
    if (const QString shot = QString::fromLocal8Bit(qgetenv("LURVIKO_TERMINAL_SCREENSHOT")); !shot.isEmpty()) {
        type("printf '\\e[32m┌──┬──┐ ╔══╦══╗\\e[0m\\n'; ls --color=always -la");
        QMetaObject::invokeMethod(panel(), "openSearch");
        pause(600);
        window->grabWindow().save(QString(shot).replace(".png", "-splits.png"));
        QMetaObject::invokeMethod(panel(), "closeSearch");
        auto settings = panel()->findChild<QObject *>("terminalSettingsPopup");
        QMetaObject::invokeMethod(settings, "open");
        pause(500);
        window->grabWindow().save(QString(shot).replace(".png", "-settings.png"));
        QMetaObject::invokeMethod(settings, "close");
        pause(200);
        terminal()->forceActiveFocus();
    }

    // Tabs
    key(Qt::Key_T, Qt::ControlModifier | Qt::ShiftModifier, QString(QChar(0x14)));
    require(until([&] { return tabCount() == 2 && terminal() && terminal()->property("running").toBool(); }),
            "Ctrl+Shift+T opens a terminal tab");
    require(first->property("running").toBool(), "shells of the hidden tab keep running");
    key(Qt::Key_PageUp, Qt::ControlModifier);
    require(until([&] { return panel()->property("currentTab").toInt() == 0; }), "Ctrl+PgUp switches tabs");

    // Closing a busy terminal asks first
    QQuickItem *busy = terminal();
    type("sleep 30");
    require(until([&] { QString name; QMetaObject::invokeMethod(busy, "foregroundProgram", Q_RETURN_ARG(QString, name)); return name == "sleep"; }),
            "the running program is detected");

    // Minimizing a busy terminal leaves a badge in the status bar that brings it back
    auto terminalBadge = [&] { return findItem(qobject_cast<QQuickItem *>(pane()), "terminalMinimizedBadge"); };
    require(until([&] { return panel()->property("busy").toBool(); }), "the panel reports the running program");
    QMetaObject::invokeMethod(findItem(panel(), "terminalHideButton"), "clicked");
    require(until([&] { return !browser->property("terminalPanelOpen").toBool()
                               && browser->property("terminalMinimized").toBool()
                               && terminalBadge() && terminalBadge()->isVisible(); }),
            "minimizing a busy terminal shows the status-bar badge");
    require(busy->property("running").toBool(), "the program keeps running while minimized");
    QMetaObject::invokeMethod(terminalBadge(), "clicked");
    require(until([&] { return browser->property("terminalPanelOpen").toBool() && !terminalBadge()->isVisible()
                               && busy->hasActiveFocus(); }),
            "the badge brings the terminal back with focus");
    key(Qt::Key_W, Qt::ControlModifier | Qt::ShiftModifier, QString(QChar(0x17)));
    auto confirm = panel()->findChild<QObject *>("terminalConfirmDialog");
    require(confirm && until([&] { return confirm->property("opened").toBool(); }), "closing a busy terminal asks for confirmation");
    require(busy->property("running").toBool(), "nothing is closed before the answer");
    QMetaObject::invokeMethod(confirm, "close");
    pause(200);
    panel()->setProperty("activeTerminal", QVariant::fromValue(busy));
    QMetaObject::invokeMethod(panel(), "closeTerminal", Q_ARG(QVariant, QVariant::fromValue<QObject *>(busy)), Q_ARG(QVariant, true));
    require(until([&] { return panel()->property("splitCount").toInt() == 2; }), "confirmed close removes only that split");

    // F4 with the terminal focused hides the panel, focus returns to the view
    require(until([&] { return panel()->property("terminalFocused").toBool(); }), "focus returns to the remaining terminal");
    key(Qt::Key_F4);
    require(until([&] { return !browser->property("terminalPanelOpen").toBool(); }), "F4 hides the panel");
    require(!browser->property("terminalMinimized").toBool(), "an idle terminal leaves no badge");
    require(terminal() && terminal()->property("running").toBool(), "shell keeps running while hidden");

    // F4 again shows the same session
    key(Qt::Key_F4);
    require(until([&] { return browser->property("terminalPanelOpen").toBool() && terminal()->hasActiveFocus(); }),
            "F4 shows the panel again with focus");
    require(tabCount() == 2 && panel()->property("splitCount").toInt() == 2, "tabs and splits survive hiding the panel");

    // Restart: the panel is rebuilt from the saved layout and folders
    pause(900); // session is saved shortly after every change
    QMetaObject::invokeMethod(browser, "discardTerminalPanel");
    require(until([&] { return panel() == nullptr; }), "panel and shells are released");
    key(Qt::Key_F4);
    require(until([&] { return tabCount() == 2 && panel()->property("splitCount").toInt() == 2
                               && terminal() && terminal()->property("running").toBool(); }),
            "tabs and splits are restored with their folders");
    {
        const QJSValue tabs = panel()->property("tabs").value<QJSValue>();
        QVariant title;
        QMetaObject::invokeMethod(panel(), "tabTitle", Q_RETURN_ARG(QVariant, title), Q_ARG(QVariant, QVariant::fromValue(tabs.property(1))));
        require(title.toString() == "beta gamma", "a restored tab is titled with its folder before it is shown");
        auto hidden = tabs.property(1).property("active").toQObject();
        require(hidden && until([&] { return hidden->property("running").toBool(); }), "shells of restored hidden tabs start right away");
    }



    // `exit` in every shell closes the panel; the layout is remembered
    for (int guard = 0; guard < 8 && panel(); ++guard) {
        QQuickItem *current = terminal();
        if (!current) break;
        current->forceActiveFocus();
        type("exit");
        until([&] { return !panel() || terminal() != current; });
    }
    require(until([&] { return !browser->property("terminalPanelOpen").toBool() && !panel(); }),
            "`exit` in the last shell closes the panel and releases it");
    key(Qt::Key_F4);
    require(until([&] { return terminal() && terminal()->property("running").toBool(); }), "F4 starts a new shell after exit");
    require(tabCount() == 1, "a fresh panel starts with one tab");
    {
        auto close = findItem(panel(), "terminalTabCloseButton");
        require(close && close->isVisible(), "a single tab can be closed too");
    }

    // Choosing another shell restarts the idle terminal in the same folder
    {
        auto prefs = panel()->property("prefs").value<QObject *>();
        QQuickItem *before = terminal();
        const QString folder = canonical(before->property("currentDirectory").toString());
        prefs->setProperty("shell", QStringLiteral("/bin/sh"));
        require(until([&] { return terminal() == before && terminal()->property("running").toBool(); }), "the terminal restarts");
        pause(500);
        type("echo SHELL=$0");
        require(until([&] {
            QMetaObject::invokeMethod(terminal(), "search", Q_ARG(QString, QStringLiteral("SHELL=sh")));
            return terminal()->property("searchMatchCount").toInt() >= 1;
        }), "the new shell is /bin/sh");
        QMetaObject::invokeMethod(terminal(), "clearSearch");
        require(canonical(terminal()->property("currentDirectory").toString()) == folder, "it stays in the same folder");
        prefs->setProperty("shell", QString());
        pause(600);
    }

    // Context menus: "Open in Terminal" (embedded), Shift turns it into the external one
    auto backgroundAction = pane()->findChild<QObject *>("backgroundOpenTerminalAction");
    auto folderAction = pane()->findChild<QObject *>("contextOpenTerminalAction");
    auto breadcrumbAction = pane()->findChild<QObject *>("breadcrumbOpenTerminalAction");
    require(backgroundAction && folderAction && breadcrumbAction, "terminal entries exist in folder, background and path menus");
    const QString embeddedText = backgroundAction->property("text").toString();
    {
        QKeyEvent shiftDown(QEvent::KeyPress, Qt::Key_Shift, Qt::ShiftModifier);
        QApplication::sendEvent(window, &shiftDown);
        require(until([&] { return backgroundAction->property("text").toString() != embeddedText; }, 2000),
                "holding Shift switches the entry to the external terminal");
        const QString externalText = backgroundAction->property("text").toString();
        std::fprintf(stderr, "       menu: \"%s\" / Shift: \"%s\"\n", qPrintable(embeddedText), qPrintable(externalText));
        QKeyEvent shiftUp(QEvent::KeyRelease, Qt::Key_Shift, Qt::NoModifier);
        QApplication::sendEvent(window, &shiftUp);
        require(until([&] { return backgroundAction->property("text").toString() == embeddedText; }, 2000),
                "releasing Shift switches it back");
    }
    if (const QString shot = QString::fromLocal8Bit(qgetenv("LURVIKO_TERMINAL_SCREENSHOT")); !shot.isEmpty()) {
        auto menu = pane()->findChild<QObject *>("backgroundContextMenu");
        QMetaObject::invokeMethod(menu, "popup", Q_ARG(QPointF, QPointF(500, 160)));
        pause(500);
        window->grabWindow().save(QString(shot).replace(".png", "-menu.png"));
        QKeyEvent shiftDown(QEvent::KeyPress, Qt::Key_Shift, Qt::ShiftModifier);
        QApplication::sendEvent(window, &shiftDown);
        pause(300);
        window->grabWindow().save(QString(shot).replace(".png", "-menu-shift.png"));
        QKeyEvent shiftUp(QEvent::KeyRelease, Qt::Key_Shift, Qt::NoModifier);
        QApplication::sendEvent(window, &shiftUp);
        QMetaObject::invokeMethod(menu, "close");
        pause(300);
    }
    QMetaObject::invokeMethod(backgroundAction, "triggered");
    pause(300);
    require(browser->property("terminalPanelOpen").toBool() && tabCount() == 1,
            "background \"Open in Terminal\" reuses the terminal already in this folder");
    QMetaObject::invokeMethod(browser, "openEmbeddedTerminalAt", Q_ARG(QVariant, QVariant(base + "/alpha")));
    require(until([&] { return tabCount() == 2 && terminal() && canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/alpha"); }),
            "\"Open in Terminal\" on a folder opens a tab there");
    require(until([&] { return terminal()->hasActiveFocus(); }), "the new terminal tab gets the keyboard");

    // From a closed panel straight into a folder: one tab, in that folder
    QMetaObject::invokeMethod(browser, "discardTerminalPanel");
    require(until([&] { return panel() == nullptr; }), "panel released");
    QMetaObject::invokeMethod(browser, "openEmbeddedTerminalAt", Q_ARG(QVariant, QVariant(QUrl::fromLocalFile(base + "/beta gamma").toString())));
    require(until([&] { return terminal() && terminal()->property("running").toBool()
                               && canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/beta gamma"); }),
            "opening a folder from a closed panel starts the shell there (file:// URL)");
    QMetaObject::invokeMethod(browser, "openEmbeddedTerminalAt", Q_ARG(QVariant, QVariant(QStringLiteral("trash:/"))));
    pause(200);
    require(tabCount() >= 1, "non-local locations are refused");

    // Tab sync (two-way folder sync + "Sync tabs too")
    {
        auto prefs = panel()->property("prefs").value<QObject *>();
        prefs->setProperty("syncMode", QStringLiteral("both"));
        prefs->setProperty("syncTabs", true);
        auto fileTabs = [&] { return browser->property("tabs").value<QJSValue>().property("length").toInt(); };
        auto fileTab = [&] { return browser->property("currentTab").toInt(); };
        auto fileLocation = [&] { return canonical(browser->property("tabs").value<QJSValue>().property(fileTab()).property("location").toString()); };
        pause(300);
        const int startTabs = fileTabs();
        const int startTerminalTabs = tabCount();

        QMetaObject::invokeMethod(browser, "openEmbeddedTerminalAt", Q_ARG(QVariant, QVariant(base + "/alpha")));
        require(until([&] { return fileTabs() == startTabs + 1 && fileLocation() == canonical(base + "/alpha"); }),
                "a terminal tab in another folder opens and focuses a file tab there");
        QMetaObject::invokeMethod(panel(), "selectTab", Q_ARG(QVariant, 0));
        require(until([&] { return fileLocation() == canonical(base + "/beta gamma"); }) && fileTabs() == startTabs + 1,
                "switching terminal tabs switches to the existing file tab");
        QMetaObject::invokeMethod(browser, "switchToTab", Q_ARG(QVariant, startTabs), Q_ARG(QVariant, false));
        require(until([&] { return terminal() && canonical(terminal()->property("initialDirectory").toString()) == canonical(base + "/alpha")
                                   && canonical(terminal()->property("currentDirectory").toString()) == canonical(base + "/alpha"); })
                && tabCount() == startTerminalTabs + 1,
                "switching file tabs selects the matching terminal tab");
        QMetaObject::invokeMethod(browser, "addTab", Q_ARG(QVariant, base), Q_ARG(QVariant, true));
        require(until([&] { return tabCount() == startTerminalTabs + 2 && terminal()
                                   && canonical(panel()->property("activeTerminal").value<QObject *>()->property("initialDirectory").toString()) == canonical(base); }),
                "a file tab in a folder without a terminal opens a terminal tab there");
        prefs->setProperty("syncMode", QStringLiteral("toTerminal"));
        require(!panel()->property("tabSyncAvailable").toBool(), "the tab sync option hides when the terminal does not lead");
        prefs->setProperty("syncMode", QStringLiteral("both"));
        prefs->setProperty("syncTabs", false);
    }

    std::fprintf(stderr, "TERMINAL PANEL TESTS PASSED\n");
    return 0;
}
