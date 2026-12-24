#include <QApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QMouseEvent>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlExpression>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSet>
#include <QStandardPaths>
#include <QTimer>
#include <QWheelEvent>
#include <cstdio>
#include <functional>
#include <grp.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <unistd.h>
#include "backend_test_types.h"
#include "directorysizeworker.h"
#include "directorysizeindex.h"

static void pause(int ms) { QEventLoop loop; QTimer::singleShot(ms, &loop, &QEventLoop::quit); loop.exec(); }
static void require(bool ok, const char *message) {
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}
static bool until(std::function<bool()> check, int timeout = 10000) {
    QElapsedTimer timer; timer.start();
    while (!check() && timer.elapsed() < timeout) pause(10);
    return check();
}
static QQuickItem *findItem(QQuickItem *root, const QString &name) {
    if (root->objectName() == name) return root;
    for (auto child : root->childItems()) if (auto found = findItem(child, name)) return found;
    return nullptr;
}
static int modeOf(const QString &path) {
    struct stat st {};
    require(::stat(QFile::encodeName(path).constData(), &st) == 0, "fixture stat succeeds");
    return st.st_mode & 07777;
}
// Blocks of one entry itself.
static qint64 own(const QString &path) {
    struct stat st {};
    return ::lstat(QFile::encodeName(path).constData(), &st) == 0 ? qint64(st.st_blocks) * 512 : 0;
}
// What `du -sB1 path` reports: the allocated blocks of the entry and of
// everything below it, directories included, a file with several names once.
static qint64 usage(const QString &path, QSet<QPair<quint64, quint64>> &seen) {
    struct stat st {};
    if (::lstat(QFile::encodeName(path).constData(), &st) != 0) return 0;
    if (!S_ISDIR(st.st_mode)) {
        if (st.st_nlink > 1) {
            const QPair<quint64, quint64> file(st.st_dev, st.st_ino);
            if (seen.contains(file)) return 0;
            seen.insert(file);
        }
        return qint64(st.st_blocks) * 512;
    }
    qint64 total = qint64(st.st_blocks) * 512;
    for (const auto &name : QDir(path).entryList(QDir::AllEntries | QDir::Hidden | QDir::System | QDir::NoDotAndDotDot))
        total += usage(path + "/" + name, seen);
    return total;
}
static qint64 usage(const QString &path) {
    QSet<QPair<quint64, quint64>> seen;
    return usage(path, seen);
}
static double cpuSeconds() {
    rusage usage{}; getrusage(RUSAGE_SELF, &usage);
    return usage.ru_utime.tv_sec + usage.ru_utime.tv_usec / 1e6
        + usage.ru_stime.tv_sec + usage.ru_stime.tv_usec / 1e6;
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setOrganizationName("Lurviko-QA"); app.setApplicationName("Properties");
    QQuickStyle::setStyle("Basic");
    // REGISTER_BACKEND_TYPES
    const QString base = QString::fromLocal8Bit(qgetenv("LURVIKO_PROPERTIES_TEST_ROOT")) + "/fixture";
    require(QDir().mkpath(base), "fixture directory created");
    // Footer and Properties share one recursive snapshot, including per-child
    // contributions so selecting visible items does not count hidden siblings.
    const QString sizeRoot = base + "-size-snapshot";
    require(QDir().mkpath(sizeRoot + "/nested/deeper"), "size fixture created");
    for (const auto &entry : QList<QPair<QString, int>>{{"visible.txt", 3}, {".hidden", 7}, {"nested/deeper/data", 5}}) {
        QFile file(sizeRoot + "/" + entry.first);
        require(file.open(QIODevice::WriteOnly) && file.write(QByteArray(entry.second, 'x')) == entry.second, "size fixture bytes");
    }
    require(::symlink(QFile::encodeName(sizeRoot).constData(), QFile::encodeName(sizeRoot + "/loop").constData()) == 0, "size symlink loop fixture");
    {
        // Folder sizes are off by default: Properties measures the chosen
        // items directly and the size service is not involved at all.
        require(!FolderSizeSettings::instance()->enabled() && !DirectorySizeIndex::instance()->enabled(),
                "folder sizes are off by default");
        FilePropertiesManager footer, direct;
        direct.setStatsSource(&footer);
        footer.inspectCached(sizeRoot);
        require(!footer.calculating() && !footer.statsAvailable() && !footer.restoreCachedStats(sizeRoot),
                "nothing is calculated for the visible folder while folder sizes are off");
        direct.inspect(sizeRoot);
        require(direct.calculating() && until([&] { return direct.statsReady(); }), "one folder is measured on request");
        require(direct.totalSize() == usage(sizeRoot) && direct.fileCount() == 3 && direct.folderCount() == 2
                && direct.statsState() == "ready", "a direct measurement is exact");
        direct.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/nested", sizeRoot + "/nested/deeper"});
        require(until([&] { return direct.statsReady(); })
                && direct.totalSize() == own(sizeRoot + "/visible.txt") + usage(sizeRoot + "/nested")
                && direct.fileCount() == 2 && direct.folderCount() == 2, "a selection is measured directly");
        direct.inspect(sizeRoot);
        direct.cancelInspection();
        pause(100);
        require(!direct.calculating() && !direct.statsReady(), "closing Properties drops the measurement");
        direct.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/.hidden"});
        require(direct.statsReady() && !direct.calculating(), "plain files need no scan");
        const auto cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
        require(!DirectorySizeIndex::instance()->busy() && !QDir(cache + "/directory-size-index").exists(),
                "no size database appears while folder sizes are off");
        FolderSizeSettings::instance()->setEnabled(true);
        std::fprintf(stderr, "PASS: folder sizes off by default, direct exact measurements, idle size service\n");
    }
    FilePropertiesManager directoryStats, sharedProperties;
    sharedProperties.setStatsSource(&directoryStats);
    directoryStats.inspect(sizeRoot);
    sharedProperties.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/nested"});
    require(until([&] { return directoryStats.statsReady() && sharedProperties.statsReady(); }), "in-flight size request is shared");
    // Sizes are bytes on disk, as `du` reports them: whole blocks, and the folders themselves.
    const qint64 visibleBytes = own(sizeRoot + "/visible.txt"), hiddenBytes = own(sizeRoot + "/.hidden"),
        nestedBytes = usage(sizeRoot + "/nested");
    require(visibleBytes >= 3 && visibleBytes % 512 == 0, "size fixture occupies whole blocks");
    require(directoryStats.totalSize() == usage(sizeRoot) && sharedProperties.totalSize() == visibleBytes + nestedBytes,
            "recursive size includes hidden files without following symlinks; subsets stay exact");
    sharedProperties.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/.hidden", sizeRoot + "/nested", sizeRoot + "/loop"});
    require(!sharedProperties.calculating() && sharedProperties.totalSize() == usage(sizeRoot) - own(sizeRoot),
            "all-selected Properties reuses ready footer bytes synchronously: everything but the folder itself");
    require(sharedProperties.fileCount() == 3 && sharedProperties.folderCount() == 2, "shared snapshot preserves file/folder counts");
    sharedProperties.inspect(sizeRoot + "/nested");
    require(!sharedProperties.calculating() && sharedProperties.totalSize() == nestedBytes && sharedProperties.folderCount() == 1, "single subfolder reuses snapshot excluding its root count");
    {
        // kio-admin locations are the same local filesystem: Properties show
        // local contents/sizes from the shared index instead of KIO's 4 KiB.
        FilePropertiesManager adminProperties;
        adminProperties.setStatsSource(&directoryStats);
        adminProperties.inspect(QStringLiteral("admin://") + sizeRoot + "/nested");
        require(until([&] { return adminProperties.statsReady() || adminProperties.statsAvailable(); }),
                "admin:/// folder Properties obtain index statistics");
        require(adminProperties.allLocal() && adminProperties.totalSize() == nestedBytes && adminProperties.fileCount() == 1
                && adminProperties.folderCount() == 1, "admin:/// folder shows the same contents as the local path");
        adminProperties.inspectSelection({QStringLiteral("admin://") + sizeRoot + "/visible.txt",
                                          QStringLiteral("admin://") + sizeRoot + "/nested"});
        require(until([&] { return adminProperties.statsReady(); }) && adminProperties.allLocal()
                && adminProperties.totalSize() == visibleBytes + nestedBytes, "admin:/// multi-selection is counted like the local selection");
    }
    directoryStats.inspect(sizeRoot);
    sharedProperties.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/nested"});
    sharedProperties.cancelInspection();
    require(until([&] { return directoryStats.statsReady(); }), "closing Properties does not cancel the footer owner");
    require(!sharedProperties.statsReady(), "cancelled consumer ignores shared completion");

    // Files that already had individual Properties inspected must aggregate
    // without being blocked by a separate, possibly long-running footer scan.
    FilePropertiesManager instantSelection;
    instantSelection.setStatsSource(&directoryStats);
    instantSelection.inspectSelection({sizeRoot + "/visible.txt", sizeRoot + "/.hidden"});
    require(instantSelection.statsReady() && !instantSelection.calculating()
            && instantSelection.totalSize() == visibleBytes + hiddenBytes && instantSelection.fileCount() == 2
            && instantSelection.folderCount() == 0,
            "ordinary file selection sums lstat block counts immediately without queuing a scan");
    // A previously inspected directory's recursive size must be just as
    // reusable, including its own folder and all nested hidden entries.
    FilePropertiesManager inspectedChild, cachedSelection;
    inspectedChild.inspect(sizeRoot + "/nested");
    require(until([&] { return inspectedChild.statsReady(); }), "single child inspection completes");
    cachedSelection.inspectSelection({sizeRoot + "/nested", sizeRoot + "/visible.txt"});
    require(cachedSelection.statsReady() && !cachedSelection.calculating()
            && cachedSelection.totalSize() == visibleBytes + nestedBytes && cachedSelection.fileCount() == 2
            && cachedSelection.folderCount() == 2,
            "selection reuses previously inspected directory snapshot immediately");
    cachedSelection.inspectSelection({sizeRoot + "/nested", sizeRoot + "/nested/deeper",
                                      sizeRoot + "/visible.txt"});
    require(cachedSelection.statsReady() && !cachedSelection.calculating()
            && cachedSelection.totalSize() == visibleBytes + nestedBytes && cachedSelection.folderCount() == 2,
            "reused snapshots do not double-count selected descendants");

    std::fprintf(stderr, "PASS: shared recursive footer/Properties snapshot, hidden subsets, symlink exclusion and independent consumer cancellation\n");
    // Direct disk Properties and the footer share the bounded index too;
    // backgroundStats must not create a second, independently scanning pool.
    const QString idleRoot = base + "-idle-size";
    const QString idleChild = idleRoot + "/alt öğe/derin";
    require(QDir().mkpath(idleChild), "idle-size tree created");
    const QString seed = idleRoot + "/seed";
    { QFile file(seed); require(file.open(QIODevice::WriteOnly) && file.write("x") == 1, "size seed created"); }
    QString linkSeed = seed;
    for (int index = 0; index < 80000; ++index) {
        // Keep each inode below filesystem hard-link limits (notably ext4
        // under CI's overlayfs). Four files under 80,001 names: the tree
        // occupies those four files and its directories, not 80,001 copies.
        if (index > 0 && index % 20000 == 0) {
            linkSeed = base + "-size-seed-" + QString::number(index);
            require(QFile::copy(seed, linkSeed), "additional size seed created outside scanned tree");
        }
        require(::link(QFile::encodeName(linkSeed).constData(), QFile::encodeName(idleChild + "/item-" + QString::number(index)).constData()) == 0,
                "cached-tree hardlink fixture created");
    }
    const qint64 idleBytes = usage(idleRoot);
    require(idleBytes >= 4 * own(seed) && idleBytes < 80001 * own(seed) / 100, "hard-link fixture occupies its files once");
    FilePropertiesManager idleStats, demandingProperties;
    idleStats.setProperty("backgroundStats", true);
    demandingProperties.setStatsSource(&idleStats);
    int partialUpdates = 0;
    qint64 lastPartialBytes = 0;
    const auto progressConnection = QObject::connect(&idleStats, &FilePropertiesManager::propertiesChanged, [&] {
        if (!idleStats.calculating() || idleStats.statsAvailable() || idleStats.fileCount() == 0) return;
        require(!idleStats.statsReady(), "partial bytes never become a reusable final snapshot");
        require(idleStats.totalSize() >= lastPartialBytes && idleStats.totalSize() <= idleBytes,
                "background progress is a monotonic lower bound of the final total");
        lastPartialBytes = idleStats.totalSize();
        ++partialUpdates;
    });
    QElapsedTimer scanClock; scanClock.start();
    const double beforeCpu = cpuSeconds();
    idleStats.inspect(idleRoot + "/");
    const bool sharedCompleted = until([&] { return idleStats.statsReady(); }, 20000);
    if (!sharedCompleted) {
        const auto state = DirectorySizeIndex::instance()->snapshot(idleRoot);
        std::fprintf(stderr, "SHARED TIMEOUT: state=%s calculating=%d complete=%d bytes=%lld error=%s busy=%d manager=%s managerCalculating=%d\n",
            qPrintable(state.state), state.calculating, state.complete, state.totals.bytes,
            qPrintable(state.error), DirectorySizeIndex::instance()->busy(), qPrintable(idleStats.path()), idleStats.calculating());
    }
    require(sharedCompleted, "shared background size scan finishes");
    const qint64 backgroundMs = scanClock.elapsed();
    const double workCpu = cpuSeconds() - beforeCpu;
    std::fprintf(stderr, "SHARED SIZE: %lld ms for 80k files, %.4f CPU seconds\n", backgroundMs, workCpu);
    require(idleStats.totalSize() == idleBytes && idleStats.fileCount() == 80001 && idleStats.folderCount() == 2,
            "shared scan reports exactly what the tree occupies on disk");
    require(partialUpdates <= backgroundMs / 450 + 1, "size progress publishes at most twice a second");
    require(DirectorySizeIndex::instance()->snapshot(idleRoot).totals.bytes == idleBytes,
            "direct disk Properties uses the central index rather than a second scan pool");
    QObject::disconnect(progressConnection);
    demandingProperties.inspect(idleRoot + "/alt öğe");
    require(until([&] { return demandingProperties.statsReady(); }, 10000)
            && demandingProperties.totalSize() == usage(idleRoot + "/alt öğe") && demandingProperties.fileCount() == 80000,
            "Properties reuses the footer's selected child subtotal");
    demandingProperties.cancelInspection();
    require(idleStats.statsReady() && idleStats.totalSize() == idleBytes,
            "closing a consumer preserves the footer's result");
    std::fprintf(stderr, "PASS: direct Properties shares the bounded index, exact totals and consumer cancellation\n");
    // Ready totals are shared through source wrappers, survive detachment and
    // return immediately; active-worker cancellation is covered by the size suite.
    FilePropertiesManager cachedReader, otherReader;
    cachedReader.setProperty("backgroundStats", true);
    otherReader.setProperty("backgroundStats", true);
    cachedReader.inspectCached(idleRoot);
    FilePropertiesManager *cachedSource = nullptr;
    for (auto source : app.findChildren<FilePropertiesManager *>("cachedDirectorySize"))
        if (source->path() == idleRoot) cachedSource = source;
    require(cachedSource, "shared cache exposes the same index result");
    int cacheRestarts = 0;
    QObject::connect(cachedSource, &FilePropertiesManager::calculatingChanged, [&] {
        if (cachedSource->calculating()) ++cacheRestarts;
    });
    otherReader.inspectCached(idleRoot);
    cachedReader.cancelInspection();
    otherReader.cancelInspection();
    pause(100);
    require(!cachedSource->calculating(), "leaving the last visible reader cancels unneeded work");
    require(cachedReader.restoreCachedStats(idleRoot), "returning restores the cached result or in-flight scan immediately");
    require(until([&] { return cachedReader.statsReady(); }, 20000),
            "returning reuses the central cached result");
    require(cachedReader.totalSize() == idleBytes, "cached recursive total is exact");
    cachedReader.cancelInspection();
    const int completedRestarts = cacheRestarts;
    require(cachedReader.restoreCachedStats(idleRoot) && cachedReader.statsReady() && !cachedReader.calculating()
            && cacheRestarts == completedRestarts, "completed totals return synchronously without a new worker");
    otherReader.inspectCached(idleChild);
    require(until([&] { return otherReader.statsReady(); }, 20000) && otherReader.totalSize() == usage(idleChild),
            "huge flat directories retain exact totals with bounded subtotal storage");
    FilePropertiesManager flatSubset;
    flatSubset.setStatsSource(&otherReader);
    flatSubset.inspectSelection({idleChild + "/item-0", idleChild + "/item-79999"});
    require(until([&] { return flatSubset.statsReady(); }) && flatSubset.totalSize() == 2 * own(seed),
            "subsets spanning cached and uncached children still get exact Properties totals");
    // Two names of the same file occupy it once.
    flatSubset.inspectSelection({idleChild + "/item-0", idleChild + "/item-1"});
    require(until([&] { return flatSubset.statsReady(); }) && flatSubset.totalSize() == own(seed) && flatSubset.fileCount() == 2,
            "two selected names of one file are counted once");
    otherReader.cancelInspection();
    require(until([&] { return !DirectorySizeIndex::instance()->busy(); }), "navigation metadata checks settle");
    const int restartsBeforeDelta = cacheRestarts;
    const QString added = idleChild + "/added";
    qint64 deltaListings = 0;
    const auto deltaConnection = QObject::connect(DirectorySizeIndex::instance(), &DirectorySizeIndex::workCompleted,
        [&](qint64, qint64 listings) { deltaListings += listings; });
    require(::link(QFile::encodeName(seed).constData(), QFile::encodeName(added).constData()) == 0,
            "nested cache invalidation fixture created");
    cachedReader.invalidateCachedStats(added);
    cachedReader.inspectCached(idleRoot);
    // One more name of a file that is already there: one more file, no more data.
    require(until([&] { return cachedReader.statsReady() && cachedReader.fileCount() == 80002
                && cachedReader.totalSize() == usage(idleRoot); }, 20000)
            && cacheRestarts == restartsBeforeDelta + 1 && deltaListings == 0,
            "nested operations apply one delta without restarting or relisting the cached tree");
    QObject::disconnect(deltaConnection);
    QFile::remove(added);
    cachedReader.invalidateCachedStats(added);
    cachedReader.cancelInspection();
    // The shared cache is finite even if many different directories are visited.
    for (int i = 0; i < 35; ++i) {
        const QString path = base + "-cached-" + QString::number(i);
        require(QDir().mkpath(path), "cache eviction directory created");
        otherReader.inspectCached(path);
        require(until([&] { return otherReader.statsReady(); }), "empty cached directory completes");
    }
    otherReader.cancelInspection();
    require(app.findChildren<FilePropertiesManager *>("cachedDirectorySize").size() <= 32,
            "cache has at most 32 source objects, including completed results");
    std::fprintf(stderr, "PASS: shared in-flight/ready size cache, navigation reattachment, nested invalidation and bounded eviction\n");
    const QString wideRoot = base + "-wide-size";
    for (int i = 0; i < 4112; ++i) {
        const QString branch = wideRoot + "/branch-" + QString::number(i);
        require(QDir().mkpath(branch), "wide size branch created");
        require(::link(QFile::encodeName(seed).constData(), QFile::encodeName(branch + "/data").constData()) == 0,
                "wide size branch file created");
    }
    auto cancelledSize = std::make_shared<std::atomic_bool>(false);
    const auto wideSize = scanDirectorySize(wideRoot, cancelledSize,
        std::make_shared<std::atomic_int>(1), std::make_shared<DirectorySizeProgress>(), true);
    require(wideSize.bytes == usage(wideRoot) && wideSize.files == 4112 && wideSize.folders == 4112
            && wideSize.children.size() == 4096,
            "bounded child storage still counts every descendant in omitted branches");
    std::fprintf(stderr, "PASS: bounded subtotal storage preserves totals beyond 4096 nested branches\n");
    const QString longName = "LICENSE-FontAwesome-with-a-very-long-file-name.txt";
    const QString path = base + "/" + longName;
    { QFile file(path); require(file.open(QIODevice::WriteOnly), "fixture opens"); file.write("Permission and filename layout test\n"); }
    require(::chmod(QFile::encodeName(path).constData(), 0640) == 0, "initial mode set");
    FilePropertiesManager manager;
    manager.inspect(QUrl::fromLocalFile(path).toString());
    require(manager.permissionMode() == 0640 && manager.permissionsText() == "rw-r-----", "actual owner/group/other permissions read");
    require(manager.permissionsEditable() && !manager.ownerName().isEmpty() && !manager.groupName().isEmpty(), "editable ownership metadata available");
    require(!manager.setPermissionMode(-1) && !manager.setPermissionMode(01000), "invalid modes rejected");
    require(manager.setPermissionMode(0750) && modeOf(path) == 0750, "execute bit and individual permissions saved");
    require(manager.setPermissionMode(0000) && modeOf(path) == 0000, "owner can remove all access");
    require(manager.setPermissionMode(0640) && modeOf(path) == 0640, "owner can restore permissions without read access");
    const QString folderName = "Folder-with-a-very-long-name-that-needs-padding";
    const QString folder = base + "/" + folderName;
    QDir().mkpath(folder);
    require(::chmod(QFile::encodeName(folder).constData(), 01750) == 0, "sticky folder fixture set");
    manager.inspect(folder);
    require(manager.setPermissionMode(0700) && modeOf(folder) == 01700, "directory traversal changes preserve sticky bit");
    const QString hardlink = base + "/hardlink.txt";
    require(::link(QFile::encodeName(path).constData(), QFile::encodeName(hardlink).constData()) == 0, "hardlink fixture created");
    manager.inspect(hardlink);
    require(manager.linkType() == "hardlink" && manager.setPermissionMode(0600) && modeOf(path) == 0600, "hardlinks share inode permissions");
    QFile::remove(hardlink);
    const QString link = base + "/link.txt";
    require(::symlink(QFile::encodeName(path).constData(), QFile::encodeName(link).constData()) == 0, "symlink fixture created");
    manager.inspect(link);
    require(!manager.permissionsEditable() && !manager.setPermissionMode(0777) && modeOf(path) == 0600, "symlink target permissions never changed");
    QFile::remove(link);
    const QString replaced = base + "/replace.txt";
    { QFile file(replaced); require(file.open(QIODevice::WriteOnly), "replacement fixture opens"); }
    manager.inspect(replaced);
    QFile::remove(replaced);
    require(::symlink(QFile::encodeName(path).constData(), QFile::encodeName(replaced).constData()) == 0, "replacement symlink created");
    require(!manager.setPermissionMode(0777) && modeOf(path) == 0600, "symlink replacement after inspect rejected");
    QFile::remove(replaced);
    manager.inspect("smb://example.invalid/share/file");
    require(!manager.permissionsEditable() && !manager.setPermissionMode(0777), "remote permissions do not use local chmod");
    std::fprintf(stderr, "PASS: local permissions, execute, ownership, directory access, special bits, no-read recovery and link boundaries\n");

    const QString nested = folder + "/nested";
    QDir().mkpath(nested);
    const QStringList enclosed = {folder + "/plain.txt", folder + "/program.sh", folder + "/.hidden.txt", nested + "/deep.txt"};
    for (const auto &item : enclosed) {
        QFile file(item); require(file.open(QIODevice::WriteOnly), "recursive fixture opens"); file.write("fixture"); file.close();
        ::chmod(QFile::encodeName(item).constData(), item.endsWith("program.sh") ? 0700 : 0600);
    }
    const QString externalLink = folder + "/outside";
    require(::symlink(QFile::encodeName(path).constData(), QFile::encodeName(externalLink).constData()) == 0, "recursive external symlink created");
    manager.inspect(folder);
    require(manager.availableOwners().contains(manager.ownerName()) && manager.availableGroups().contains(manager.groupName()), "current ownership is in available choices");
    require(manager.availableOwners(true).contains("root") && manager.availableGroups(true).contains("root"), "administrator choices enumerate system users and groups");
    require(manager.applyAccess(0750, manager.ownerName(), manager.groupName(), true), "recursive operation starts asynchronously");
    require(manager.accessBusy(), "recursive operation reports busy before event-loop completion");
    require(until([&] { return !manager.accessBusy(); }), "recursive operation finishes");
    require(manager.accessFailed() == 0 && manager.accessCompleted() == 6, "all regular and hidden descendants processed once");
    require(modeOf(folder) == 01750 && modeOf(nested) == 0750, "recursive directory access and sticky bit preserved");
    require(modeOf(enclosed[0]) == 0640 && modeOf(enclosed[1]) == 0750
            && modeOf(enclosed[2]) == 0640 && modeOf(enclosed[3]) == 0640, "recursive +X keeps documents non-executable");
    require(modeOf(path) == 0600, "recursive changes never leave through a symlink");
    if (::geteuid() != 0) {
        require(!manager.applyAccess(0750, "root", manager.groupName(), false, false), "ownership escalation requires explicit administrator authentication");
    }
    manager.inspect(path);
    const QString originalGroup = manager.groupName();
    for (const auto &name : manager.availableGroups()) {
        if (name == originalGroup) continue;
        const auto group = ::getgrnam(name.toLocal8Bit().constData());
        if (!group) continue;
        const gid_t expected = group->gr_gid;
        require(manager.applyAccess(0600, manager.ownerName(), name), "ordinary-user group change starts");
        require(until([&] { return !manager.accessBusy(); }), "member-group change finishes");
        if (manager.accessFailed()) std::fprintf(stderr, "Group change error: %s\n", qPrintable(manager.accessError()));
        require(manager.accessFailed() == 0, "member-group change succeeds without administrator authentication");
        struct stat result {};
        require(::stat(QFile::encodeName(path).constData(), &result) == 0 && result.st_gid == expected, "selected group is actually saved on disk");
        require(manager.applyAccess(0600, manager.ownerName(), originalGroup)
                && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0, "original group can be restored");
        break;
    }
    if (::geteuid() != 0 && !manager.availableGroups().contains("root")) {
        require(manager.applyAccess(0600, manager.ownerName(), "root"), "unauthorized group change runs with ordinary OS authority");
        require(until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 1
                && !manager.accessError().isEmpty() && manager.groupName() == originalGroup,
                "OS refuses a non-member group and the failure is reported without changing ownership");
    }
    const QString cancelFolder = QString::fromLocal8Bit(qgetenv("LURVIKO_PROPERTIES_TEST_ROOT")) + "/cancel";
    QDir().mkpath(cancelFolder);
    for (int i = 0; i < 1000; ++i) { QFile file(cancelFolder + "/" + QString::number(i)); require(file.open(QIODevice::WriteOnly), "cancel fixture opens"); }
    manager.inspect(cancelFolder);
    bool cancelled = false;
    QObject::connect(&manager, &FilePropertiesManager::accessFinished, &app, [&](bool, bool stopped, int, int) { cancelled = stopped; });
    require(manager.applyAccess(0700, manager.ownerName(), manager.groupName(), true), "cancellable recursive operation starts");
    manager.cancelAccess();
    require(until([&] { return !manager.accessBusy(); }) && cancelled, "cancellation settles without blocking the UI");
    std::fprintf(stderr, "PASS: recursive +X, hidden descendants, ownership lists, ordinary-user authority, symlink boundaries and cancellation\n");

    const QString accessFolder = QString::fromLocal8Bit(qgetenv("LURVIKO_PROPERTIES_TEST_ROOT")) + "/folder-access";
    require(QDir().mkpath(accessFolder), "folder access fixture created");
    const QString svgPath = accessFolder + "/icon.svg";
    const QByteArray svgBytes = "<svg xmlns=\"http://www.w3.org/2000/svg\"><path d=\"M0 0h1v1z\"/></svg>";
    { QFile svg(svgPath); require(svg.open(QIODevice::WriteOnly) && svg.write(svgBytes) == svgBytes.size(), "SVG access fixture written"); }
    manager.inspect(accessFolder);
    require(manager.applyAccess(0644, manager.ownerName(), manager.groupName())
            && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0,
            "folder permission code 0644 applies without writing file contents");
    DirectoryModel accessDirectory;
    accessDirectory.setLocation(QUrl::fromLocalFile(accessFolder).toString());
    require(until([&] { return !accessDirectory.loading(); }), "inaccessible directory load finishes");
    if (::geteuid() != 0)
        require(!accessDirectory.errorString().isEmpty() && accessDirectory.rowCount() == 0,
                "missing directory search permission reports access error instead of fabricated zero-byte files");
    require(manager.applyAccess(0744, manager.ownerName(), manager.groupName())
            && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0,
            "folder traversal can be restored through the permission editor");
    accessDirectory.refresh();
    require(until([&] { return !accessDirectory.loading() && accessDirectory.rowCount() == 1; }), "restored folder displays its file again");
    require(accessDirectory.errorString().isEmpty()
            && accessDirectory.data(accessDirectory.index(0, 0), DirectoryModel::SizeRole).toLongLong() == svgBytes.size(),
            "restored folder shows actual SVG size");
    { QFile svg(svgPath); require(svg.open(QIODevice::ReadOnly) && svg.readAll() == svgBytes, "SVG bytes unchanged after removing and restoring folder access"); }
    std::fprintf(stderr, "PASS: folder 0644 access error, editor recovery and unchanged SVG contents\n");

    const QString bulkBase = QString::fromLocal8Bit(qgetenv("LURVIKO_PROPERTIES_TEST_ROOT")) + "/bulk";
    const QString tree = bulkBase + "/tree", first = tree + "/first", second = tree + "/second", third = bulkBase + "/third";
    require(QDir().mkpath(tree), "bulk tree created");
    const QStringList bulkFiles{first, second, third};
    const QList<int> originalModes{0640, 0704, 0600};
    for (int i = 0; i < bulkFiles.size(); ++i) {
        QFile file(bulkFiles[i]); require(file.open(QIODevice::WriteOnly), "bulk fixture opens");
        file.write(QByteArray(5 + i, 'a' + i)); file.close();
        require(::chmod(QFile::encodeName(bulkFiles[i]).constData(), originalModes[i]) == 0, "bulk mode set");
    }
    require(::chmod(QFile::encodeName(tree).constData(), 0755) == 0, "bulk directory mode set");
    const QString bulkLink = bulkBase + "/outside-link";
    require(::symlink(QFile::encodeName(path).constData(), QFile::encodeName(bulkLink).constData()) == 0, "bulk external link created");
    manager.inspectSelection({tree, first, QUrl::fromLocalFile(first).toString(), third, bulkLink});
    require(manager.multiple() && manager.selectionCount() == 4 && manager.selectedFolders() == 1
            && manager.selectedFiles() == 2 && manager.selectedLinks() == 1, "selection counts deduplicate paths and classify links separately");
    require(manager.commonLocation().isEmpty() && until([&] { return !manager.calculating(); }), "mixed locations and asynchronous totals settle");
    // The link counts with its own blocks (a long target takes one), never with its target's.
    require(manager.totalSize() == usage(tree) + own(third) + own(bulkLink)
            && manager.fileCount() == 3 && manager.folderCount() == 1,
            "parent/child selection counted once and external symlink target excluded from total");
    require(manager.permissionsEditable() && manager.mixedPermissionMask() != 0, "mixed editable modes recognized");
    require(!manager.setPermissionMode(0777) && !manager.setFolderIcon("folder") && !manager.setLinkTarget(path),
            "single-item setters cannot accidentally modify one item of a bulk selection");
    require(manager.applySelectionAccess(0020, 0020, "", "", true)
            && until([&] { return !manager.accessBusy(); }), "bulk recursive bit edit finishes");
    require(manager.accessFailed() == 0 && manager.accessCompleted() == 4
            && modeOf(first) == 0660 && modeOf(second) == 0724 && modeOf(third) == 0620
            && modeOf(tree) == 0775 && modeOf(path) == 0600,
            "only requested bit changes; recursive duplicates and symlink targets stay safe");
    manager.inspectSelection(bulkFiles);
    const QString bulkOwner = manager.ownerName(), bulkGroup = manager.groupName();
    require(manager.applySelectionAccess(0, 0, bulkOwner, bulkGroup)
            && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0,
            "bulk ownership-only operation is supported");
    require(modeOf(first) == 0660 && modeOf(second) == 0724 && modeOf(third) == 0620,
            "ownership-only operation preserves each item's distinct mode");
    for (const auto &name : manager.availableGroups()) {
        if (name == bulkGroup) continue;
        const auto group = ::getgrnam(name.toLocal8Bit().constData()); if (!group) continue;
        const gid_t expected = group->gr_gid;
        require(manager.applySelectionAccess(0, 0, "", name)
                && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0, "bulk member-group changes succeed");
        for (const auto &item : bulkFiles) {
            struct stat st {}; require(::stat(QFile::encodeName(item).constData(), &st) == 0 && st.st_gid == expected,
                                       "bulk group is actually saved for every selected file");
        }
        require(manager.applySelectionAccess(0, 0, "", bulkGroup)
                && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0, "bulk original groups restored");
        break;
    }
    require(!manager.applySelectionAccess(0777, -1, "", "")
            && !manager.applySelectionAccess(0, 0, "lurviko-no-such-user", ""), "invalid masks and owners rejected before changing anything");
    if (::geteuid() != 0)
        require(!manager.applySelectionAccess(0, 0, "root", ""), "bulk ownership escalation needs administrator authentication");
    manager.inspectSelection({first, bulkBase + "/missing"});
    require(!manager.applySelectionAccess(0777, 0777, "", "") && modeOf(first) == 0660,
            "missing item refuses the entire batch before any mutation");
    manager.inspectSelection({first, "smb://example.invalid/share/file"});
    require(!manager.allLocal() && !manager.permissionsEditable() && !manager.applySelectionAccess(0777, 0777, "", ""),
            "remote/mixed selection cannot be mistaken for local paths");
    if (manager.administratorAvailable()) {
        manager.inspectSelection({third, tree});
        require(manager.applySelectionAccess(0777, 0777, "", "", true, true)
                && until([&] { return !manager.accessBusy(); }) && manager.accessFailed() == 0,
                "descriptor-based administrator helper handles writable trees without path-based jobs");
        require(modeOf(third) == 0777 && modeOf(first) == 0666 && modeOf(path) == 0600,
                "helper changes selected roots/descendants but never the external symlink target");
    }
    for (int i = 0; i < bulkFiles.size(); ++i) {
        QFile file(bulkFiles[i]); require(file.open(QIODevice::ReadOnly) && file.readAll() == QByteArray(5 + i, 'a' + i),
                                        "bulk permission and ownership changes preserve file contents");
    }
    std::fprintf(stderr, "PASS: bulk totals, mixed permissions, ownership changes, recursion, administrator helper and selection boundaries\n");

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
    width: 1000; height: 820; visible: true
    LanguageManager {id: lang; language: "en"}
    FavoritesModel {id: favorites}
    QuickAccessModel {id: quickAccess}
    AdminEditManager {id: admin}
    QtObject {id: auth; property string googleAccessToken: ""; property string oneDriveAccessToken: ""}
    QtObject {id: prefs}
    QtObject {id: cloud}
    BrowsePage {
        objectName: "browser"; anchors.fill: parent
        lang: lang; contentIndexModel: null; musicPlayer: null; favoritesModel: favorites; quickAccessModel: quickAccess
        adminEditor: admin; cloudAuth: auth; cloudIntegrationPreferences: prefs
        googleDrive: cloud; oneDrive: cloud; initialLocation: fixturePath
    }
}
)qml");
    require(!engine.rootObjects().isEmpty(), "properties QML fixture loads");
    auto window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
    window->requestActivate(); pause(250);
    auto browser = findItem(window->contentItem(), "browser");
    auto pane = qobject_cast<QQuickItem *>(browser->property("activePane").value<QObject *>());
    DirectoryModel *directory = nullptr;
    for (auto candidate : browser->findChildren<DirectoryModel *>())
        if (candidate->location() == QUrl::fromLocalFile(base).toString()) directory = candidate;
    require(directory && until([&] { return !directory->loading() && directory->rowCount() == 2; }), "file and folder list ready");
    pane->setProperty("gridMode", true);
    pane->setProperty("folderPreviewsEnabled", false);
    auto context = qmlContext(directory);
    const auto eval = [&](const QString &expression) {
        QQmlExpression code(context, pane, expression); auto value = code.evaluate();
        if (code.hasError()) std::fprintf(stderr, "%s\n", qPrintable(code.error().toString()));
        require(!code.hasError(), "QML expression executes"); return value;
    };
    auto footerStats = pane->findChild<FilePropertiesManager *>("directorySizeProperties");
    auto footerLabel = findItem(pane, "directorySizeLabel");
    require(footerStats && footerLabel && until([&] { return footerStats->statsReady() && (footerLabel->property("ready").toBool() || footerLabel->property("cached").toBool()); }), "footer prepares the real recursive directory size");
    require(footerLabel->isVisible() && !footerLabel->property("text").toString().contains(QChar(0x2026)), "footer displays a completed size beside item count");
    require(until([&] { return !DirectorySizeIndex::instance()->busy(); }), "initial filesystem notifications settle");
    qint64 visibilityListings = 0;
    const qint64 beforeVisibilityBytes = footerStats->totalSize();
    const auto visibilityConnection = QObject::connect(DirectorySizeIndex::instance(), &DirectorySizeIndex::workCompleted,
        [&](qint64, qint64 listings) { visibilityListings += listings; });
    pane->setVisible(false); pause(30); pane->setVisible(true); pause(450);
    require(footerStats->statsReady() && footerStats->totalSize() == beforeVisibilityBytes && visibilityListings == 0,
            "showing an unchanged pane validates metadata without recursively listing the cached tree");
    QObject::disconnect(visibilityConnection);
    const QString originalLocation = pane->property("currentLocation").toString();
    pane->setProperty("currentLocation", QUrl::fromLocalFile(base + "/" + folderName).toString());
    require(until([&] { return footerStats->statsReady() && footerStats->path() == folder; }), "child footer prepares once");
    qint64 returnListings = 0;
    const auto returnConnection = QObject::connect(DirectorySizeIndex::instance(), &DirectorySizeIndex::workCompleted,
        [&](qint64, qint64 listings) { returnListings += listings; });
    pane->setProperty("currentLocation", originalLocation);
    require(until([&] { return footerStats->statsReady() && footerStats->path() == base; }, 300)
            && footerStats->totalSize() == beforeVisibilityBytes && returnListings == 0,
            "real browser navigation restores the cached parent before a new tree scan can start");
    QObject::disconnect(returnConnection);
    require(until([&] { return !directory->loading() && directory->rowCount() == 2; }), "parent model returns");
    pause(450);
    require(footerStats->statsReady() && footerStats->totalSize() > 0, "navigation metadata verification preserves a ready cached total");
    // Regression: returning to the parent directory must not make the child
    // Properties dialog depend on the parent's background calculating flag.
    const int returnChildRow = directory->indexOfUrl(QUrl::fromLocalFile(folder).toString());
    require(returnChildRow >= 0 && QMetaObject::invokeMethod(pane, "selectIndex",
                Q_ARG(QVariant, QVariant(returnChildRow)), Q_ARG(QVariant, QVariant(0))),
            "returning home selects the child for Properties");
    eval("showPropertiesForSelection()");
    auto returnChildDialog = pane->findChild<QObject *>("filePropertiesDialog");
    require(returnChildDialog && until([&] { return returnChildDialog->property("opened").toBool(); }),
            "child Properties opens after returning to parent");
    require(until([&] { return eval("fileProperties.statsAvailable").toBool() &&
                !eval("fileProperties.calculating").toBool(); }, 10000),
            "child Properties resolves independently after leaving and reentering parent");
    QMetaObject::invokeMethod(returnChildDialog, "close");
    footerStats->inspect(idleRoot);
    eval("scheduleDirectorySize(true); scheduleDirectorySize(true)");
    require(until([&] { return footerStats->statsReady() && footerStats->path() == base; }, 20000),
            "refreshes queued during a scan restore the visible-directory result");
    require(!DirectorySizeIndex::instance()->snapshot(idleRoot).calculating,
            "replaced footer demand does not keep the old directory calculation alive");
    // Put a large tree inside the visible fixture, then keep changes arriving
    // while it is scanned, as happens in a live Home directory.
    const qint64 originalSize = footerStats->totalSize();
    const QString liveTree = base + "/live-home";
    require(QDir().rename(idleRoot, liveTree), "large live-directory fixture moved into browser");
    eval("scheduleDirectorySize(true)");
    require(until([&] { return footerStats->calculating() && footerStats->path() == base; }), "visible large-tree scan starts");
    require(until([&] { return footerLabel->property("partial").toBool(); }, 20000), "footer shows a lower bound before a large scan finishes");
    require(footerLabel->property("text").toString().contains(QChar(0x2248))
            && !footerLabel->property("ready").toBool(), "previous footer is marked as cached while a new subtree is indexed");
    require(until([&] { return footerStats->statsReady(); }, 20000), "visible large-tree scan reaches its exact result");
    const QString completedFooter = footerLabel->property("text").toString();
    eval("scheduleDirectorySize(true)");
    require(footerStats->statsReady() && footerLabel->property("text").toString() == completedFooter,
            "debounced refresh retains a completed total until the next scan actually starts");
    eval("directorySizeTimer.stop(); directorySizeNeedsRefresh=false");
    require(QDir().rename(liveTree, idleRoot), "large test tree restored outside UI fixture");
    directory->refresh();
    require(until([&] { return !directory->loading() && directory->rowCount() == 2
            && footerStats->statsReady() && footerStats->totalSize() == originalSize; }, 20000),
            "watcher refresh restores exact fixture totals after a large child is removed");
    eval("selectAll(); showPropertiesForSelection()");
    auto sizeDialog = pane->findChild<QObject *>("filePropertiesDialog");
    require(sizeDialog && until([&] { return sizeDialog->property("opened").toBool(); }), "all-selected Properties opens");
    // The footer is the folder as `du` sees it; the selection is everything in it, without the folder's own blocks.
    require(!eval("fileProperties.calculating").toBool()
            && eval("fileProperties.totalSize").toLongLong() == footerStats->totalSize() - own(base),
            "all-selected real Properties uses the footer snapshot without a new scan");
    QMetaObject::invokeMethod(sizeDialog, "close");
    {
        require(until([&] { return !DirectorySizeIndex::instance()->busy(); }), "size service settles before it is switched off");
        int sizeJobs = 0;
        const auto jobs = QObject::connect(DirectorySizeIndex::instance(), &DirectorySizeIndex::workCompleted,
            [&](qint64, qint64) { ++sizeJobs; });
        FolderSizeSettings::instance()->setEnabled(false);
        require(!footerLabel->isVisible() && !footerStats->calculating() && !footerStats->statsAvailable(),
                "switching folder sizes off removes the footer size at once");
        directory->refresh(); pane->setVisible(false); pause(30); pane->setVisible(true);
        eval("scheduleDirectorySize(true)");
        pause(700);
        require(!footerLabel->isVisible() && !footerStats->calculating() && sizeJobs == 0
                && !DirectorySizeIndex::instance()->busy(), "refreshing and showing a pane calculates nothing while off");
        const int row = directory->indexOfUrl(QUrl::fromLocalFile(folder).toString());
        require(row >= 0 && QMetaObject::invokeMethod(pane, "selectIndex", Q_ARG(QVariant, QVariant(row)),
                    Q_ARG(QVariant, QVariant(0))), "folder selected while sizes are off");
        eval("showPropertiesForSelection()");
        require(until([&] { return sizeDialog->property("opened").toBool() && eval("fileProperties.statsReady").toBool(); })
                && eval("fileProperties.totalSize").toLongLong() == usage(folder) && sizeJobs == 0,
                "Properties still measures the chosen folder while folder sizes are off");
        QMetaObject::invokeMethod(sizeDialog, "close");
        QObject::disconnect(jobs);
        auto sizes = FolderSizeSettings::instance();
        sizes->refreshCacheBytes();
        require(sizes->cacheBytes() > 0, "stored sizes are kept when the setting is switched off");
        sizes->clearCache();
        require(until([&] { return sizes->cacheBytes() == 0; }) && !sizes->enabled(), "clearing deletes the stored sizes");
        sizes->setEnabled(true);
        require(until([&] { return footerStats->statsReady() && footerStats->totalSize() == usage(base); }, 20000),
                "sizes are collected anew after clearing");
        sizes->clearCache();
        require(sizes->enabled(), "clearing leaves the setting on");
        require(until([&] { return footerLabel->isVisible() && footerStats->statsReady()
                    && footerStats->totalSize() == usage(base); }, 20000), "switching them on brings the footer size back");
        std::fprintf(stderr, "PASS: footer hidden and idle while folder sizes are off, restored when switched on\n");
    }
    const auto select = [&](const QString &name) {
        const int index = directory->indexOfUrl(QUrl::fromLocalFile(base + "/" + name).toString());
        require(index >= 0 && QMetaObject::invokeMethod(pane, "selectIndex", Q_ARG(QVariant, QVariant(index)), Q_ARG(QVariant, QVariant(0))), "fixture selected");
        pause(120); window->grabWindow(); pause(40);
        return index;
    };
    for (int size : {104, 168, 360}) {
        pane->setProperty("iconSize", size);
        for (const auto &name : {longName, folderName}) {
            const int index = select(name);
            require(eval(QString(R"js((function() {
                grid.forceLayout(); const item = grid.itemAtIndex(%1);
                if (!item) return false;
                function find(root, name) { if (root.objectName === name) return root;
                    for (const child of root.children) { const found = find(child, name); if (found) return found; }
                    return null; }
                const label = find(item, "gridFileName"), frame = find(item, "gridItemHighlight");
                if (!label || !frame) return false;
                const point = label.mapToItem(frame, 0, 0);
                return frame.visible && point.x >= 9 && point.x + label.width <= frame.width - 9;
            })())js").arg(index)).toBool(), "long file/folder labels remain inside selected border with padding");
        }
    }
    std::fprintf(stderr, "PASS: file and folder label padding at minimum/default/maximum icon sizes\n");
    pane->setProperty("iconSize", 168);
    select(longName);
    require(QMetaObject::invokeMethod(pane, "openPropertiesForSelection"), "properties action opens");
    pause(200);
    auto popup = eval("propertiesDialog").value<QObject *>();
    require(popup && popup->property("visible").toBool(), "properties popup visible");
    require(popup->property("currentTab").toString() == "general", "properties opens on the General tab");
    popup->setProperty("currentTab", "access");
    pause(120);
    auto scroll = findItem(window->contentItem(), "filePropertiesScroll");
    auto execution = findItem(window->contentItem(), "allowFileExecution");
    auto apply = findItem(window->contentItem(), "applyFilePermissions");
    require(scroll && execution && apply, "permission editor and apply button rendered");
    auto hint = findItem(window->contentItem(), "specialPermissionsHint");
    require(hint && hint->property("text").toString().contains("setuid")
            && hint->property("text").toString().contains("setgid"), "special permission safety hint is visible in Properties");
    const auto click = [&](QQuickItem *item) {
        const QPointF pos = item->mapToScene(QPointF(9, item->height() / 2));
        const QPointF global = window->mapToGlobal(pos.toPoint());
        // Construct each event right before delivery: creating the release
        // first updates the device's shared event point, and Qt 6.8 then
        // delivers the pending press with an already released point.
        QMouseEvent press(QEvent::MouseButtonPress, pos, global, Qt::LeftButton, Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(window, &press);
        QMouseEvent release(QEvent::MouseButtonRelease, pos, global, Qt::LeftButton, Qt::NoButton, Qt::NoModifier);
        QApplication::sendEvent(window, &release); pause(100);
    };
    auto flick = scroll->property("contentItem").value<QObject *>();
    require(flick, "properties scrollbar has a flickable");
    flick->setProperty("contentY", 0);
    const QPointF wheelPoint = scroll->mapToScene(QPointF(scroll->width() / 2, scroll->height() / 2));
    QWheelEvent wheel(wheelPoint, window->mapToGlobal(wheelPoint.toPoint()), QPoint(), QPoint(0, -120),
                      Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
    QApplication::sendEvent(window, &wheel);
    // One tab may be shorter than a wheel step; expect the step or the end.
    const double reachable = qMin(200.0, flick->property("contentHeight").toDouble() - scroll->height());
    require(reachable <= 0 || until([&] { return flick->property("contentY").toDouble() >= reachable - 1; }, 1200),
            "one mouse-wheel notch moves the properties content by the configured step");
    const QPointF local = execution->mapToItem(scroll, QPointF());
    flick->setProperty("contentY", flick->property("contentY").toDouble() + local.y() - scroll->height() / 2);
    pause(200); window->grabWindow();
    require(!apply->property("enabled").toBool(), "unchanged permissions cannot apply");
    click(execution);
    require(apply->property("enabled").toBool() && modeOf(path) == 0600, "execute checkbox edits draft without changing disk");
    window->grabWindow().save("/tmp/lurviko-properties-light.png");
    click(apply);
    require(modeOf(path) == 0700 && !apply->property("enabled").toBool(), "Apply saves execute bit and refreshes draft");
    auto groupRead = findItem(window->contentItem(), "permissionGroupRead");
    auto groupWrite = findItem(window->contentItem(), "permissionGroupWrite");
    require(groupRead && groupWrite, "individual group controls rendered");
    click(groupRead);
    require(apply->property("enabled").toBool() && popup->property("permissionDraft").toInt() == 0740,
            "group read edits its own mode bit");
    click(apply);
    require(modeOf(path) == 0740, "individual group permission saved to disk");
    click(groupWrite);
    require(popup->property("permissionDraft").toInt() == 0760 && modeOf(path) == 0740,
            "unsaved group write remains a draft");
    QMetaObject::invokeMethod(popup, "close"); pause(100);
    QMetaObject::invokeMethod(pane, "openPropertiesForSelection"); pause(200);
    popup->setProperty("currentTab", "access"); pause(80);
    require(execution->property("checked").toBool() && groupRead->property("checked").toBool()
            && !groupWrite->property("checked").toBool(), "reopening keeps saved permissions and discards unsaved drafts");
    auto modeInput = findItem(window->contentItem(), "permissionModeInput");
    require(modeInput, "editable octal mode input rendered");
    modeInput->forceActiveFocus();
    modeInput->setProperty("text", "0644");
    QMetaObject::invokeMethod(modeInput, "textEdited"); pause(20);
    require(popup->property("permissionDraft").toInt() == 0644 && !execution->property("checked").toBool(), "octal typing immediately updates the permission checkboxes");
    modeInput->setProperty("text", "06"); QMetaObject::invokeMethod(modeInput, "textEdited"); pause(20);
    require(!apply->property("enabled").toBool() && modeOf(path) == 0740, "incomplete octal input cannot be applied");
    modeInput->setProperty("text", "0644"); QMetaObject::invokeMethod(modeInput, "textEdited");
    QMetaObject::invokeMethod(modeInput, "accepted");
    require(until([&] { return modeOf(path) == 0644; }), "Enter saves valid octal mode");
    auto adminToggle = findItem(window->contentItem(), "administratorAccessPermissions");
    auto ownerCombo = findItem(window->contentItem(), "permissionOwnerCombo");
    auto groupCombo = findItem(window->contentItem(), "permissionGroupCombo");
    require(adminToggle && ownerCombo && groupCombo, "owner/group selectors and administrator toggle rendered");
    if (adminToggle->property("enabled").toBool()) {
        const QPointF adminPoint = adminToggle->mapToItem(scroll, QPointF());
        flick->setProperty("contentY", flick->property("contentY").toDouble() + adminPoint.y() - scroll->height() / 2);
        pause(120); click(adminToggle);
        require(popup->property("administratorDraft").toBool()
                && ownerCombo->property("count").toInt() > 1 && groupCombo->property("count").toInt() > 1,
                "administrator toggle exposes system accounts without invoking authentication");
        click(adminToggle);
        require(!popup->property("administratorDraft").toBool()
                && (::geteuid() == 0 || ownerCombo->property("count").toInt() == 1), "ordinary owner choices are restored when administrator mode is disabled");
    }
    eval("if (!AppTheme.dark) AppTheme.toggle()"); pause(150);
    window->grabWindow().save("/tmp/lurviko-properties-dark.png");
    QMetaObject::invokeMethod(popup, "close");
    select(folderName);
    QMetaObject::invokeMethod(pane, "openPropertiesForSelection");
    require(until([&] { return popup->property("visible").toBool()
                && popup->property("permissionDraft").toInt() == (modeOf(folder) & 0777); }),
            "reopened properties finishes loading the folder permissions");
    popup->setProperty("currentTab", "access"); pause(80);
    auto accessWarning = findItem(window->contentItem(), "folderTraversalWarning");
    require(accessWarning && !accessWarning->isVisible(), "accessible folder does not show a traversal warning");
    modeInput->forceActiveFocus(); modeInput->setProperty("text", "0644");
    QMetaObject::invokeMethod(modeInput, "textEdited"); pause(20);
    require(accessWarning->isVisible(), "folder code without search bits explains inaccessible metadata before applying");
    modeInput->setProperty("text", "0755"); QMetaObject::invokeMethod(modeInput, "textEdited"); pause(20);
    require(!accessWarning->isVisible(), "valid folder search bits remove the warning");
    QMetaObject::invokeMethod(popup, "close");
    select(longName); window->grabWindow().save("/tmp/lurviko-filename-padding.png");
    std::fprintf(stderr, "PASS: real properties UI draft, execute toggle, Apply and reopening; light/dark previews saved\n");
    eval("root.selectAll(); itemContextMenu.open()"); pause(200);
    require(eval(R"js((function() {
        for (let i = 0; i < itemContextMenu.count; ++i) {
            const item = itemContextMenu.itemAt(i);
            if (item && item.shortcutAction === "properties") return item.visible && item.enabled;
        }
        return false;
    })())js").toBool(), "context menu exposes Properties for a multi-selection");
    eval("itemContextMenu.close(); root.showPropertiesForSelection()");
    require(until([&] { return popup->property("visible").toBool() && popup->property("multiple").toBool(); }),
            "Properties shortcut/action opens for multiple selected items");
    popup->setProperty("currentTab", "access"); pause(80);
    require(!apply->property("enabled").toBool() && ownerCombo->property("value").toString().isEmpty()
            && groupCombo->property("value").toString().isEmpty(), "bulk drafts initially preserve all ownership and permission values");
    require(modeInput->property("text").toString().isEmpty() && !execution->isVisible(),
            "mixed octal mode has no misleading first-item value or single-file execution control");
    auto uiProperties = eval("fileProperties").value<QObject *>();
    require(uiProperties && until([&] { return !uiProperties->property("calculating").toBool(); })
            && uiProperties->property("selectionCount").toInt() == 2
            && uiProperties->property("selectedFolders").toInt() == 1, "bulk UI uses an aggregate selection snapshot");
    auto ownerExecute = findItem(window->contentItem(), "permissionOwnerExecute");
    require(ownerExecute && ownerExecute->property("checkState").toInt() == Qt::PartiallyChecked,
            "different permission bits display indeterminate checkboxes");
    flick->setProperty("contentY", 0);
    const QPointF bitPosition = ownerExecute->mapToItem(scroll, QPointF());
    flick->setProperty("contentY", flick->property("contentY").toDouble() + bitPosition.y() - scroll->height() / 2);
    pause(120); click(ownerExecute);
    require(popup->property("permissionMask").toInt() == 0100 && apply->property("enabled").toBool(),
            "clicking an indeterminate permission edits only that bit");
    const int oldFileMode = modeOf(path), oldFolderMode = modeOf(folder);
    click(apply);
    require(until([&] { return modeOf(path) == (oldFileMode | 0100) && !uiProperties->property("accessBusy").toBool(); })
            && modeOf(folder) == oldFolderMode && !apply->property("enabled").toBool(),
            "bulk UI Apply updates selected files, preserves unrelated folder bits and clears saved drafts");
    // Exercise the editable field with the keep-values row present. This also
    // verifies group-only Apply works with a blank mixed permission mode.
    const int groupChoiceCount = eval("propertiesDialog.groupChoices.length").toInt();
    for (int i = 1; i < groupChoiceCount; ++i) {
        const QString choice = eval(QString("propertiesDialog.groupChoices[%1]").arg(i)).toString();
        if (choice == bulkGroup) continue;
        const auto group = ::getgrnam(choice.toLocal8Bit().constData()); if (!group) continue;
        const gid_t expected = group->gr_gid;
        auto groupEditor = findItem(groupCombo, "accountEditor");
        require(groupEditor, "bulk group has an editable text field");
        groupEditor->forceActiveFocus();
        groupEditor->setProperty("text", choice);
        require(QMetaObject::invokeMethod(groupEditor, "textEdited"), "bulk group text edit activates");
        require(popup->property("groupDraft").toString() == choice
                && popup->property("permissionMask").toInt() == 0 && apply->property("enabled").toBool(),
                "group-only draft is applicable without assigning a common permission mode");
        click(apply);
        require(until([&] { return !uiProperties->property("accessBusy").toBool(); }), "bulk UI group changes finish");
        for (const auto &item : {path, folder}) {
            struct stat st {}; require(::stat(QFile::encodeName(item).constData(), &st) == 0 && st.st_gid == expected,
                                       "bulk UI saves the chosen group on files and folders");
        }
        require(modeOf(path) == (oldFileMode | 0100) && modeOf(folder) == oldFolderMode,
                "bulk UI group-only change does not overwrite different permission codes");
        break;
    }
    modeInput->forceActiveFocus(); modeInput->setProperty("text", "0640");
    QMetaObject::invokeMethod(modeInput, "textEdited");
    require(popup->property("permissionMask").toInt() == 0777, "typing full octal mode explicitly edits all ordinary bits");
    modeInput->setProperty("text", "06"); QMetaObject::invokeMethod(modeInput, "textEdited");
    require(!apply->property("enabled").toBool(), "incomplete bulk octal mode cannot apply");
    modeInput->setProperty("text", "0640"); QMetaObject::invokeMethod(modeInput, "textEdited");
    modeInput->setFocus(false); pause(100);
    window->grabWindow().save("/tmp/lurviko-bulk-properties-dark.png");
    QMetaObject::invokeMethod(popup, "close");
    std::fprintf(stderr, "PASS: bulk Properties UI, mixed-state editing, Apply and octal validation\n");
    return 0;
}
