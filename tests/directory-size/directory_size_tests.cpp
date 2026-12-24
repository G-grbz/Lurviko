#include "filemetadata_p.h"
#include "directorysizeindex.h"
#include "directorywatchsubscription.h"
#include "directorysizestore_p.h"
#include "diskusagescan.h"
#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QProcess>
#include <QSignalSpy>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QTemporaryDir>
#include <QTest>
#include <QScopeGuard>
#include <QThread>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/inotify.h>
#include <unistd.h>

class DirectorySizeTests : public QObject {
    Q_OBJECT
    // Sizes are bytes on disk, so fixtures hold real data: "size" blocks of
    // 4 KiB. Different sizes then stay different on any filesystem.
    static void write(const QString& path, int size)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile file(path);
        const QByteArray data(qsizetype(size) * 4096, 'x');
        if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate) || file.write(data) != data.size())
            qFatal("Cannot create size fixture");
    }
    // Blocks of one entry itself.
    static qint64 own(const QString& path)
    {
        struct stat info { };
        return ::lstat(QFile::encodeName(path).constData(), &info) == 0 ? qint64(info.st_blocks) * 512 : 0;
    }
    // What `du -sB1 path` reports, computed independently of the index: the
    // allocated blocks of the entry and of everything below it, directories
    // included, a file with several names once. "except" names subtrees that
    // stand for other filesystems.
    static qint64 usage(const QString& path, const QStringList& except = { })
    {
        QSet<QPair<quint64, quint64>> seen;
        return usage(path, except, seen);
    }
    static qint64 usage(const QString& path, const QStringList& except, QSet<QPair<quint64, quint64>>& seen)
    {
        struct stat info { };
        if (::lstat(QFile::encodeName(path).constData(), &info) != 0)
            return 0;
        if (!S_ISDIR(info.st_mode)) {
            if (info.st_nlink > 1) {
                const QPair<quint64, quint64> file(info.st_dev, info.st_ino);
                if (seen.contains(file))
                    return 0;
                seen.insert(file);
            }
            return qint64(info.st_blocks) * 512;
        }
        qint64 total = qint64(info.st_blocks) * 512;
        const auto names = QDir(path).entryList(QDir::AllEntries | QDir::Hidden | QDir::System | QDir::NoDotAndDotDot);
        for (const auto& name : names) {
            const QString child = path + QLatin1Char('/') + name;
            if (!except.contains(child))
                total += usage(child, except, seen);
        }
        return total;
    }
    static bool wait(DirectorySizeIndex& index, const QString& root, qint64 bytes, int timeout = 15000)
    {
        QElapsedTimer clock;
        clock.start();
        while (clock.elapsed() < timeout) {
            QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
            auto s = index.snapshot(root);
            if (!index.busy() && s.complete && !s.calculating && s.totals.bytes == bytes)
                return true;
            QThread::msleep(5);
        }
        const auto s = index.snapshot(root);
        qWarning() << "Size state" << s.path << s.state << s.totals.bytes << s.error << "busy"
                   << index.busy();
        return false;
    }
    // Like wait(), for a tree that changes while it is being scanned: the
    // expected size is taken once the index has settled.
    static bool waitForUsage(DirectorySizeIndex& index, const QString& root, int timeout = 15000)
    {
        QElapsedTimer clock;
        clock.start();
        while (clock.elapsed() < timeout) {
            QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
            const auto s = index.snapshot(root);
            if (!index.busy() && s.complete && !s.calculating && s.totals.bytes == usage(root))
                return true;
            QThread::msleep(5);
        }
        const auto s = index.snapshot(root);
        qWarning() << "Size state" << s.path << s.state << s.totals.bytes << "expected" << usage(root);
        return false;
    }
    static DirectorySizeWork workFor(const QString& database, const QStringList& paths, const QString& session)
    {
        DirectorySizeWork work;
        work.databasePath = database; work.requested = paths; work.session = session;
        work.cancelled = std::make_shared<std::atomic_bool>(false);
        work.demand = std::make_shared<std::atomic_int>(0);
        work.ioBusy = std::make_shared<std::atomic_bool>(false);
        work.progress = std::make_shared<DirectorySizeProgress>();
        work.watches = std::make_shared<DirectorySizeWatchState>();
        return work;
    }
private slots:
    void visibleDirectoryWatchWorksIndependentlyOfSizeIndex()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/external";
        QVERIFY(QDir().mkpath(root));
        DirectoryWatchSubscription visible;
        visible.addPath(root);
        auto *index = DirectorySizeIndex::instance();
        // Force the central size-index watch off. The file list still needs to
        // see files published externally even while its size-index subscription
        // has been removed or is being rearmed.
        index->setWatchedDirectories(&visible, {});
        QTRY_COMPARE_WITH_TIMEOUT(index->activeWatchCount(), 0, 5000);
        // The native watch is armed on its own thread.
        QTRY_VERIFY_WITH_TIMEOUT(visible.nativeDirectories().contains(root), 5000);
        QSignalSpy changes(&visible, &DirectoryWatchSubscription::directoryChanged);
        write(root + "/mkvtoolnix-output.mkv", 37);
        QTRY_VERIFY_WITH_TIMEOUT(changes.count() > 0, 5000);
        QCOMPARE(changes.constLast().at(0).toString(), root);
    }
    void externalWriterAndAtomicRenameNotifyVisibleDirectory()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/output";
        const auto database = temp.path() + "/cache/index.sqlite";
        QVERIFY(QDir().mkpath(root));
        DirectorySizeIndex index(database);
        QObject owner;
        QSignalSpy changes(&index, &DirectorySizeIndex::directoryChanged);
        index.setWatchedDirectories(&owner, {root});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 1, 5000);
        const auto part = root + "/muxing.mkv.part";
        const auto mkv = root + "/finished.mkv";
        write(part, 17); // external application creates its output
        QTRY_VERIFY_WITH_TIMEOUT(changes.count() >= 1, 5000);
        changes.clear();
        QVERIFY(QFile::rename(part, mkv)); // MKVToolNix-style atomic publish
        QTRY_VERIFY_WITH_TIMEOUT(changes.count() >= 1, 5000);
        bool matchingParent = false;
        for (const auto &args : changes)
            matchingParent |= args.at(0).toString() == root;
        QVERIFY(matchingParent);
    }
    void startupWarmupWorksWithoutAVisibleDirectoryAndReusesTheCache()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/nested/data", 17);
        // A prior Home/child scan must not be repeated while filling its parent.
        const auto child = runDirectorySizeWork(workFor(database, {root + "/nested"}, "prior-session"));
        QVERIFY(child.error.isEmpty());
        {
            DirectorySizeIndex index(database);
            QSignalSpy jobs(&index, &DirectorySizeIndex::workCompleted);
            index.warmup(root);
            QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
            QCOMPARE(jobs.size(), 1);
            QCOMPARE(jobs.first().at(1).toLongLong(), 1);
            QCOMPARE(index.activeWatchCount(), 0);
            const auto cached = readDirectorySizeSnapshots(workFor(database, {root}, "read"));
            QVERIFY2(cached.error.isEmpty(), qPrintable(cached.error));
            QCOMPARE(cached.snapshots[root].totals.bytes, usage(root));
            QVERIFY(cached.snapshots[root].complete);
            index.warmup(root);
            QVERIFY(!index.busy()); // At most one startup fill per service lifetime.
        }
        DirectorySizeIndex restarted(database);
        QSignalSpy jobs(&restarted, &DirectorySizeIndex::workCompleted);
        restarted.warmup(root);
        QTRY_VERIFY_WITH_TIMEOUT(!restarted.busy(), 10000);
        QCOMPARE(jobs.size(), 1);
        QCOMPARE(jobs.first().at(0).toLongLong(), 0);
        QCOMPARE(jobs.first().at(1).toLongLong(), 0);
        QCOMPARE(restarted.activeWatchCount(), 0);
    }
    void startupWarmupYieldsToNavigationWithoutLosingPartialRecords()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/warmup", next = temp.path() + "/visible";
        const auto database = temp.path() + "/cache/index.sqlite", seed = temp.path() + "/seed";
        write(seed, 1); write(next + "/data", 7);
        QDir().mkpath(root + "/a"); QDir().mkpath(root + "/b");
        for (int i = 0; i < 24000; ++i) {
            const auto file = root + (i < 12000 ? "/a/" : "/b/") + QString::number(i);
            QCOMPARE(::link(QFile::encodeName(seed).constData(), QFile::encodeName(file).constData()), 0);
        }
        DirectorySizeIndex index(database);
        QObject transfer, reader;
        index.setIoBusy(&transfer, true);
        index.warmup(root);
        QTest::qWait(450);
        QVERIFY(index.busy());
        QElapsedTimer latency; latency.start();
        index.retain(&reader, next); index.request(next);
        QTRY_VERIFY_WITH_TIMEOUT(index.snapshot(next).complete && !index.snapshot(next).calculating, 3000);
        QCOMPARE(index.snapshot(next).totals.bytes, usage(next));
        qInfo() << "Visible directory while startup scan yields:" << latency.elapsed() << "ms";
        const auto partial = readDirectorySizeSnapshots(workFor(database, {root + "/a", root + "/b"}, "partial"));
        QVERIFY2(partial.error.isEmpty(), qPrintable(partial.error));
        QVERIFY(partial.snapshots[root + "/a"].totals.files + partial.snapshots[root + "/b"].totals.files > 0);
        index.setIoBusy(&transfer, false);
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        const auto complete = readDirectorySizeSnapshots(workFor(database, {root}, "complete"));
        QVERIFY2(complete.error.isEmpty(), qPrintable(complete.error));
        QVERIFY(complete.snapshots[root].complete);
        // 24,000 names of one file: its blocks once, plus the directories.
        QCOMPARE(complete.snapshots[root].totals.bytes, usage(root));
        QCOMPARE(complete.snapshots[root].totals.files, 24000);
        QCOMPARE(index.activeWatchCount(), 0);
    }
    void startupWarmupKeepsMountScopesAndDoesNotForceCachedVerification()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/data", 5);
        write(root + "/disk/data", 100);
        write(root + "/virtual/data", 200);
        auto initial = workFor(database, {root}, "initial");
        initial.backgroundWarmup = true;
        initial.mountBoundaries = {root + "/disk"};
        initial.virtualRoots = {root + "/virtual"};
        const QStringList other { root + "/disk", root + "/virtual" };
        const auto first = runDirectorySizeWork(initial);
        QVERIFY2(first.error.isEmpty(), qPrintable(first.error));
        const qint64 before = usage(root, other);
        QCOMPARE(first.snapshots[root].totals.bytes, before);
        QCOMPARE(first.directoryListings, 1);
        QCOMPARE(first.fileStats, 1); // Excluded mountpoints are not even statted.
        write(root + "/data", 8);
        auto restart = initial; restart.session = "restart"; restart.invalidateAll = true;
        const auto cached = runDirectorySizeWork(restart);
        QVERIFY2(cached.error.isEmpty(), qPrintable(cached.error));
        QCOMPARE(cached.snapshots[root].totals.bytes, before);
        QCOMPARE(cached.fileStats, 0);
        QCOMPARE(cached.directoryListings, 0);
        auto refresh = initial; refresh.session = "refresh"; refresh.backgroundWarmup = false;
        const auto verified = runDirectorySizeWork(refresh);
        QVERIFY2(verified.error.isEmpty(), qPrintable(verified.error));
        QVERIFY(usage(root, other) != before);
        QCOMPARE(verified.snapshots[root].totals.bytes, usage(root, other));
    }
    void initialScanKeepsLeafRecordsAcrossDirectoriesAndUpdates()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        int files = 0;
        for (int count : {1, 63, 64, 65, 129}) {
            const auto folder = root + "/" + QString::number(count);
            for (int i = 0; i < count; ++i) {
                write(folder + "/item-" + QString::number(i), i + 1);
                ++files;
            }
        }
        const auto source = root + "/64/item-63", alias = root + "/hard-link";
        QCOMPARE(::link(QFile::encodeName(source).constData(), QFile::encodeName(alias).constData()), 0);
        ++files; // a second name is a second file entry, but no second copy on disk
        QCOMPARE(::symlink("64/item-63", QFile::encodeName(root + "/symbolic-link").constData()), 0);
        QCOMPARE(::mkfifo(QFile::encodeName(root + "/pipe").constData(), 0600), 0);
        auto first = runDirectorySizeWork(workFor(database, {root}, "initial"));
        QVERIFY2(first.error.isEmpty(), qPrintable(first.error));
        QCOMPARE(first.snapshots[root].totals.bytes, usage(root));
        QCOMPARE(first.snapshots[root].totals.files, files);
        QCOMPARE(first.snapshots[root].totals.folders, 5);
        auto children = workFor(database, {}, "restart");
        for (int count : {1, 63, 64, 65, 129})
            children.requested.append(root + "/" + QString::number(count));
        const auto cached = runDirectorySizeWork(children);
        QVERIFY2(cached.error.isEmpty(), qPrintable(cached.error));
        QCOMPARE(cached.fileStats, 0);
        QCOMPARE(cached.directoryListings, 0);
        for (int count : {1, 63, 64, 65, 129}) {
            const auto value = cached.snapshots[root + "/" + QString::number(count)];
            // "64" holds one name of the linked file; its other name is outside.
            QCOMPARE(value.totals.bytes, usage(root + "/" + QString::number(count)));
            QCOMPARE(value.totals.files, count);
        }
        write(source, 71);
        auto growth = workFor(database, {root}, "growth");
        growth.paths = {source};
        auto changed = runDirectorySizeWork(growth);
        QVERIFY2(changed.error.isEmpty(), qPrintable(changed.error));
        QCOMPARE(changed.snapshots[root].totals.bytes, usage(root)); // The file grew once, under both names.
        QCOMPARE(changed.snapshots[root].totals.files, files);
        QVERIFY(QFile::remove(root + "/129/item-128"));
        auto deletion = workFor(database, {root}, "deletion");
        deletion.paths = {root + "/129/item-128"};
        auto removed = runDirectorySizeWork(deletion);
        QCOMPARE(removed.snapshots[root].totals.bytes, usage(root));
        QCOMPARE(removed.snapshots[root].totals.files, files - 1);
    }
    void ancestorInvalidationDoesNotRescanEveryVisitedDirectory()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 50; ++i)
            write(root + "/folder-" + QString::number(i) + "/deep/data", 10);
        auto initial = runDirectorySizeWork(workFor(database, {root}, "initial"));
        QVERIFY2(initial.error.isEmpty(), qPrintable(initial.error));
        QCOMPARE(initial.snapshots[root].totals.bytes, usage(root));
        // The legacy cache marks every ancestor dirty even for a named change.
        // That flag must not turn ordinary navigation into full verification.
        {
            const QString connection = "ancestor-invalidation";
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database); QVERIFY(db.open());
            { QSqlQuery q(db); QVERIFY(q.exec("UPDATE roots SET needs_verify=1")); }
            db.close(); db = {}; QSqlDatabase::removeDatabase(connection);
        }
        for (const auto& path : QStringList{root, root + "/folder-0", root + "/folder-1"}) {
            auto result = runDirectorySizeWork(workFor(database, {path}, "restart"));
            QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
            QCOMPARE(result.directoryListings, 0);
            QCOMPARE(result.fileStats, 0);
            QVERIFY(result.snapshots[path].available);
        }
        // Preserve the specific path across an inactive period/restart and
        // update just that file, without revalidating the other 49 subtrees.
        const auto changed = root + "/folder-0/deep/data";
        write(changed, 23);
        auto hint = workFor(database, {}, "inactive");
        hint.invalidatedPaths = {changed};
        QVERIFY(runDirectorySizeWork(hint).error.isEmpty());
        auto updated = runDirectorySizeWork(workFor(database, {root}, "next"));
        QVERIFY2(updated.error.isEmpty(), qPrintable(updated.error));
        QCOMPARE(updated.snapshots[root].totals.bytes, usage(root));
        QCOMPARE(updated.fileStats, 1);
        QCOMPARE(updated.directoryListings, 0);
        auto revisit = runDirectorySizeWork(workFor(database, {root}, "again"));
        QCOMPARE(revisit.snapshots[root].totals.bytes, usage(root));
        QCOMPARE(revisit.fileStats, 0);
        QCOMPARE(revisit.directoryListings, 0);
        const qint64 beforeUnrelated = usage(root);
        write(root + "/unrelated/new/data", 7);
        auto ancestorHint = workFor(database, {}, "ancestor-hint");
        ancestorHint.invalidatedPaths = {root};
        QVERIFY(runDirectorySizeWork(ancestorHint).error.isEmpty());
        const auto child = root + "/folder-1";
        auto childVisit = runDirectorySizeWork(workFor(database, {child}, "child-visit"));
        QVERIFY(childVisit.error.isEmpty());
        QCOMPARE(childVisit.snapshots[child].totals.bytes, usage(child));
        QCOMPARE(childVisit.directoryListings, 0); // Do not scan the dirty ancestor's siblings.
        auto parentVisit = runDirectorySizeWork(workFor(database, {root}, "parent-visit"));
        QVERIFY(usage(root) > beforeUnrelated);
        QCOMPARE(parentVisit.snapshots[root].totals.bytes, usage(root));
    }
    void ancestorEventLossDoesNotRescanCachedDescendantsOnEveryVisit()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", child = root + "/folder", database = temp.path() + "/cache/index.sqlite";
        write(child + "/deep/data", 10);
        auto initial = runDirectorySizeWork(workFor(database, {root}, "initial"));
        QVERIFY2(initial.error.isEmpty(), qPrintable(initial.error));
        QCOMPARE(initial.snapshots[root].totals.bytes, usage(root));

        {
            const QString connection = "ancestor-event-loss";
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database); QVERIFY(db.open());
            {
                QSqlQuery q(db);
                QVERIFY(q.prepare("UPDATE roots SET needs_verify=2 WHERE path=?"));
                q.addBindValue(root);
                QVERIFY(q.exec());
            }
            db.close(); db = {}; QSqlDatabase::removeDatabase(connection);
        }

        for (const auto& session : {QStringLiteral("first-visit"), QStringLiteral("second-visit")}) {
            const auto result = runDirectorySizeWork(workFor(database, {child}, session));
            QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
            QCOMPARE(result.snapshots[child].totals.bytes, usage(child));
            QCOMPARE(result.fileStats, 0);
            QCOMPARE(result.directoryListings, 0);
        }
        const auto stillInvalidated = runDirectorySizeWork(workFor(database, {root}, "root-visit"));
        QVERIFY2(stillInvalidated.error.isEmpty(), qPrintable(stillInvalidated.error));
        QVERIFY(stillInvalidated.fileStats > 0);
    }
    void visibleSubscriptionsAreSharedNonRecursiveAndReleased()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", other = temp.path() + "/other";
        for (int i=0; i<1001; ++i) write(root + "/sub-" + QString::number(i) + "/file", 1);
        QDir().mkpath(other);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject a, b;
        index.setWatchedDirectories(&a, {root}); index.setWatchedDirectories(&b, {root});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 1, 10000);
        index.retain(&a, root); index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QCOMPARE(index.activeWatchCount(), 1); // scanning 1001 children adds zero watches
        index.setWatchedDirectories(&a, {other});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 2, 10000);
        index.setWatchedDirectories(&b, {});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 1, 10000);
        index.setWatchedDirectories(&a, {});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 0, 10000);
        qInfo() << "1001 subdirectories: one shared visible watch; zero after leaving";
    }
    void visibleSymlinkAliasesShareAndReleaseTheirNativeWatch()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", alias = temp.path() + "/alias";
        write(root + "/file", 1);
        QCOMPARE(::symlink(QFile::encodeName(root).constData(), QFile::encodeName(alias).constData()), 0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject a, b;
        index.setWatchedDirectories(&a, {root}); index.setWatchedDirectories(&b, {alias});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 1, 10000);
        QSignalSpy changed(&index, &DirectorySizeIndex::fileChanged);
        write(root + "/file", 2);
        QTRY_VERIFY_WITH_TIMEOUT(changed.size() >= 2, 10000);
        QSet<QString> parents; for (const auto& event : changed) parents.insert(event.at(0).toString());
        QVERIFY(parents.contains(root)); QVERIFY(parents.contains(alias));
        index.setWatchedDirectories(&a, {});
        QCOMPARE(index.activeWatchCount(), 1);
        changed.clear(); write(root + "/file", 3);
        QTRY_VERIFY_WITH_TIMEOUT(!changed.isEmpty(), 10000);
        QCOMPARE(changed.last().at(0).toString(), alias);
        index.setWatchedDirectories(&b, {}); QCOMPARE(index.activeWatchCount(), 0);
    }
    void navigationCancelsOldWorkAndPrioritizesNewDirectory()
    {
        QTemporaryDir temp;
        const auto oldRoot=temp.path()+"/old", next=temp.path()+"/next";
        write(oldRoot+"/seed", 1); write(next+"/file", 7);
        for(int i=0;i<20000;++i)
            QCOMPARE(::link(QFile::encodeName(oldRoot+"/seed").constData(),
                           QFile::encodeName(oldRoot+"/item-"+QString::number(i)).constData()),0);
        DirectorySizeIndex index(temp.path()+"/cache/index.sqlite");
        QObject oldReader, newReader, transfer;
        index.setIoBusy(&transfer, true); index.retain(&oldReader, oldRoot);
        index.request(oldRoot);
        QTest::qWait(280);
        QVERIFY(index.snapshot(oldRoot).calculating);
        QElapsedTimer latency; latency.start();
        index.release(&oldReader); index.retain(&newReader,next); index.request(next);
        QVERIFY(wait(index, next, usage(next),3000));
        QVERIFY(!index.snapshot(oldRoot).calculating);
        QCOMPARE(index.activeWatchCount(),0);
        qInfo()<<"New directory after cancellation:"<<latency.elapsed()<<"ms";
    }
    void cancellingRunningSelectionReleasesItsWorker()
    {
        QTemporaryDir temp;
        const auto slow = temp.path() + "/slow", next = temp.path() + "/next";
        write(slow + "/seed", 1); write(next + "/file", 7);
        for (int i = 0; i < 20000; ++i)
            QCOMPARE(::link(QFile::encodeName(slow + "/seed").constData(),
                           QFile::encodeName(slow + "/item-" + QString::number(i)).constData()), 0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject transfer, reader;
        index.setIoBusy(&transfer, true);
        QSignalSpy selections(&index, &DirectorySizeIndex::selectionReady);
        const auto id = index.inspectSelection({slow});
        QTest::qWait(280); QVERIFY(index.busy());
        index.cancelSelection(id);
        index.retain(&reader, next); index.request(next);
        QVERIFY(wait(index, next, usage(next), 3000));
        QCOMPARE(selections.size(), 0);
    }
    void cancelledTransactionPreservesInvisibleMutationHints()
    {
        QTemporaryDir temp;
        const auto cached = temp.path() + "/cached", slow = temp.path() + "/slow", next = temp.path() + "/next";
        write(cached + "/deep/data", 10); write(slow + "/seed", 1); write(next + "/file", 7);
        for (int i = 0; i < 20000; ++i)
            QCOMPARE(::link(QFile::encodeName(slow + "/seed").constData(),
                           QFile::encodeName(slow + "/item-" + QString::number(i)).constData()), 0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject reader, transfer;
        index.retain(&reader, cached); index.request(cached);
        QVERIFY(wait(index, cached, usage(cached))); index.release(&reader);
        write(cached + "/deep/data", 17);
        index.observePaths({cached + "/deep/data"});
        index.setIoBusy(&transfer, true); index.retain(&reader, slow); index.request(slow);
        QTest::qWait(280);
        QVERIFY(index.snapshot(slow).calculating);
        index.retain(&reader, next); index.request(next);
        QVERIFY(wait(index, next, usage(next), 3000));
        index.setIoBusy(&transfer, false);
        index.retain(&reader, cached); index.request(cached);
        QVERIFY(wait(index, cached, usage(cached)));
    }
    void sparseFilesCountTheirAllocatedData()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/images";
        QVERIFY(QDir().mkpath(root));
        // A VM-style image: a little real data, then a huge hole.
        QFile image(root + "/disk.raw");
        QVERIFY(image.open(QIODevice::WriteOnly));
        QCOMPARE(image.write(QByteArray(64 * 1024, 'x')), qint64(64 * 1024));
        QVERIFY(image.resize(qint64(64) << 30));
        image.close();
        QFile plain(root + "/notes.txt");
        QVERIFY(plain.open(QIODevice::WriteOnly));
        QCOMPARE(plain.write(QByteArray(100, 'y')), qint64(100));
        plain.close();
        struct stat imageInfo {}, plainInfo {}, viaStatx {};
        QCOMPARE(::stat(QFile::encodeName(image.fileName()).constData(), &imageInfo), 0);
        QCOMPARE(::stat(QFile::encodeName(plain.fileName()).constData(), &plainInfo), 0);
        if (imageInfo.st_blocks == 0 || qint64(imageInfo.st_blocks) * 512 >= imageInfo.st_size)
            QSKIP("The temporary filesystem does not report sparse allocation");
        // The statx fast path reports the same allocation as stat().
        QCOMPARE(directoryMetadataAt(AT_FDCWD, QFile::encodeName(image.fileName()).constData(), &viaStatx, true), 0);
        QCOMPARE(viaStatx.st_blocks, imageInfo.st_blocks);
        const qint64 allocated = qint64(imageInfo.st_blocks) * 512;
        QCOMPARE(directorySizeDiskBytes(imageInfo), allocated);
        // 100 bytes occupy a whole block (or none where the filesystem keeps them in the inode).
        QCOMPARE(directorySizeDiskBytes(plainInfo), qint64(plainInfo.st_blocks) * 512);
        // A file that was sized but never written occupies nothing ...
        struct stat unwritten { };
        unwritten.st_mode = S_IFREG | 0644;
        unwritten.st_size = qint64(8) << 30;
        QCOMPARE(directorySizeDiskBytes(unwritten), qint64(0));
        // ... except where "0 blocks" only means the filesystem does not say.
        QCOMPARE(directorySizeDiskBytes(unwritten, false), qint64(8) << 30);
        QVERIFY(directorySizeReportsBlocks(0xEF53));      // ext4
        QVERIFY(directorySizeReportsBlocks(0x01021994));  // tmpfs
        QVERIFY(!directorySizeReportsBlocks(0x65735546)); // FUSE
        QVERIFY(!directorySizeReportsBlocks(0x6969));     // NFS
        QVERIFY(QFile(root + "/empty.raw").open(QIODevice::WriteOnly));
        QVERIFY(QFile(root + "/empty.raw").resize(qint64(8) << 30));
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.request(root);
        const qint64 total = usage(root);
        QVERIFY(total >= allocated && total < (qint64(1) << 30)); // far below the 72 GiB of logical size
        QVERIFY(wait(index, root, total));
        // Growing the hole must not change the total; writing data must.
        QVERIFY(QFile(image.fileName()).resize(qint64(128) << 30));
        index.observePaths({ image.fileName() });
        index.request(root, true);
        QVERIFY(wait(index, root, total));
        QCOMPARE(usage(root), total);
        write(root + "/empty.raw", 3);
        index.observePaths({ root + "/empty.raw" });
        QVERIFY(usage(root) > total);
        QVERIFY(wait(index, root, usage(root)));
    }
    void statxAndFallbackKeepMetadataAndLinkSemantics()
    {
        QTemporaryDir temp;
        const auto path=temp.path()+"/file", link=temp.path()+"/link";
        write(path,123);
        QCOMPARE(::symlink(QFile::encodeName(path).constData(),QFile::encodeName(link).constData()),0);
        struct stat sx{}, fallback{}, symlinkInfo{};
        QCOMPARE(directoryMetadataAt(AT_FDCWD,QFile::encodeName(path).constData(),&sx),0);
        QCOMPARE(directoryMetadataAt(AT_FDCWD,QFile::encodeName(path).constData(),&fallback,false,false),0);
        QCOMPARE(sx.st_size,fallback.st_size); QCOMPARE(sx.st_ino,fallback.st_ino);
        QCOMPARE(directoryMetadataAt(AT_FDCWD,QFile::encodeName(link).constData(),&symlinkInfo,true),0);
        QVERIFY(S_ISLNK(symlinkInfo.st_mode));
    }
    void initialAndChildReuse()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/.hidden", 7);
        write(root + "/nested/data", 11);
        const auto loop = QFile::encodeName(root + "/nested/loop"), target = QFile::encodeName(root);
        QCOMPARE(::symlink(target.constData(), loop.constData()), 0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        const auto s = index.snapshot(root);
        QCOMPARE(s.totals.files, 2);
        QCOMPARE(s.totals.folders, 1);
        QCOMPARE(s.totals.children.value(root + "/nested").toMap().value("bytes").toLongLong(), usage(root + "/nested"));
        const int before = work.count();
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QTest::qWait(30);
        QCOMPARE(work.count(), before);
        index.request(root + "/nested");
        QVERIFY(wait(index, root + "/nested", usage(root + "/nested")));
        QCOMPARE(work.last().at(1).toLongLong(), 0);
    }
    void deltasAndDuplicateHints()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/one", 10);
        write(root + "/nested/two", 20);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        write(root + "/one", 15);
        index.observePaths({ root + "/one", root + "/one" });
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(QFile::remove(root + "/nested/two"));
        index.observePaths({ root + "/nested/two" });
        QVERIFY(wait(index, root, usage(root)));
        index.observePaths({ root + "/nested/two" });
        QVERIFY(wait(index, root, usage(root)));
        write(root + "/new/sub/data", 8);
        index.observeDirectory(root);
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(QDir(root + "/new").removeRecursively());
        index.observeDirectory(root);
        QVERIFY(wait(index, root, usage(root)));
    }
    void directoryRenameKeepsKnownSubtree()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/left/known/deep/data", 37);
        QDir().mkpath(root + "/right");
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        QVERIFY(QDir().rename(root + "/left/known", root + "/right/moved"));
        index.observeMove(root + "/left/known", root + "/right/moved");
        QVERIFY(wait(index, root, usage(root)));
        index.request(root + "/right/moved");
        QVERIFY(wait(index, root + "/right/moved", usage(root + "/right/moved")));
        qint64 listings = 0;
        for (const auto& event : work)
            listings += event.at(1).toLongLong();
        QVERIFY2(listings <= 2, "Known moved descendants must not be recursively relisted");
        write(root + "/right/moved/deep/data", 41);
        index.observePaths({root + "/right/moved/deep/data"});
        QVERIFY(wait(index, root, usage(root)));
    }
    void persistentSnapshotAndOfflineChanges()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/nested/data", 10);
        {
            DirectorySizeIndex index(database);
            index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
            QVERIFY(wait(index, root, usage(root)));
        }
        const qint64 offline = usage(root);
        write(root + "/nested/data", 23);
        QVERIFY(usage(root) != offline);
        DirectorySizeIndex index(database);
        bool restoredOld = false;
        connect(&index, &DirectorySizeIndex::snapshotChanged, this, [&](const QString& path) {
            const auto s = index.snapshot(path);
            if (s.available && s.calculating && s.totals.bytes == offline)
                restoredOld = true;
        });
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        // The cached total is shown at once and then compared with the disk.
        // A small tree is checked file by file, so a change made while the
        // application was off appears without an explicit Refresh.
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(restoredOld);
    }
    void cachedDeepChildDoesNotWaitForParentVerification()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        const auto child = root + "/bulk/deep/known";
        write(child + "/data", 17);
        const auto seed = temp.path() + "/seed";
        write(seed, 1);
        for (int i = 0; i < 30000; ++i)
            QCOMPARE(::link(QFile::encodeName(seed).constData(),
                         QFile::encodeName(root + "/bulk/item-" + QString::number(i)).constData()), 0);
        {
            DirectorySizeIndex initial(database);
            QElapsedTimer firstScan;
            firstScan.start();
            initial.request(root);
            QVERIFY(wait(initial, root, usage(root), 30000));
            qInfo() << "Unthrottled 30k initial scan:" << firstScan.elapsed() << "ms";
        }
        // Refuse any rewrite of an unchanged file record. Restart verification
        // must validate metadata without updating every file's generation/stamp.
        const auto connection = QStringLiteral("verification-write-guard");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery query(db);
            QVERIFY(query.exec("CREATE TRIGGER no_file_rewrites BEFORE UPDATE ON entries WHEN OLD.kind=2 "
                               "BEGIN SELECT RAISE(ABORT,'unchanged file rewritten'); END"));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        DirectorySizeIndex restarted(database);
        QObject transfer;
        restarted.setIoBusy(&transfer, true); // Keep validation active while navigating.
        QSignalSpy work(&restarted, &DirectorySizeIndex::workCompleted);
        restarted.request(root, true);
        QTRY_VERIFY_WITH_TIMEOUT(restarted.snapshot(root).available && work.count() == 1, 10000);
        QTest::qWait(260);
        QVERIFY(restarted.snapshot(root).calculating);
        QElapsedTimer latency;
        latency.start();
        restarted.request(child);
        QTRY_VERIFY_WITH_TIMEOUT(restarted.snapshot(child).available, 750);
        QCOMPARE(restarted.snapshot(child).totals.bytes, usage(child));
        QVERIFY(restarted.snapshot(root).calculating);
        qInfo() << "Cached deep-child lookup during parent verification:" << latency.elapsed() << "ms";
        QVERIFY(wait(restarted, root, usage(root), 30000));
        QVERIFY(wait(restarted, child, usage(child)));
        for (int i = 1; i < work.count(); ++i)
            QCOMPARE(work.at(i).at(1).toLongLong(), 0);
        QVERIFY(restarted.snapshot(root).error.isEmpty());
    }
    void restartRestoresBoundedWatchesWithoutWalkingFiles()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 20; ++i)
            write(root + "/dir-" + QString::number(i) + "/file", 1);
        auto initial = workFor(database, { root }, "first");
        auto result = runDirectorySizeWork(initial);
        QVERIFY(result.error.isEmpty());
        auto restarted = workFor(database, { root }, "restarted");
        restarted.watches->descriptor = ::inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
        QVERIFY(restarted.watches->descriptor >= 0);
        restarted.watches->limit = 3;
        result = runDirectorySizeWork(restarted);
        QVERIFY(result.error.isEmpty());
        QCOMPARE(result.fileStats, 0);
        QCOMPARE(result.directoryListings, 0);
        QCOMPARE(result.directoryStats, 0);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(result.snapshots.value(root).state, QString("cached"));
        result = runDirectorySizeWork(restarted);
        QCOMPARE(result.directoryStats, 0);
        QCOMPARE(result.fileStats, 0);
        QCOMPARE(result.directoryListings, 0);
    }

    void legacyVolumeAndVirtualTotalsAreDetachedWithoutErasingTheirRecords()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/system", external = root + "/usb", virtualPath = root + "/proc";
        const auto database = temp.path() + "/cache/index.sqlite";
        write(root + "/local", 7);
        write(external + "/nested/data", 29);
        write(virtualPath + "/memory", 11);
        auto original = workFor(database, { root }, "old");
        QVERIFY(runDirectorySizeWork(original).error.isEmpty());
        const qint64 fakeSize = 131072LL * 1024 * 1024 * 1024;
        int records = 0;
        const auto connection = QStringLiteral("legacy-scope-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            q.prepare("WITH RECURSIVE ancestors(id) AS (SELECT id FROM entries WHERE name='proc' "
                      "UNION ALL SELECT e.parent FROM entries e JOIN ancestors a ON e.id=a.id WHERE e.parent IS NOT NULL) "
                      "UPDATE entries SET bytes=bytes+? WHERE id IN (SELECT id FROM ancestors)");
            q.addBindValue(fakeSize - own(virtualPath + "/memory"));
            QVERIFY(q.exec());
            QVERIFY(q.exec(QString("UPDATE entries SET bytes=%1 WHERE name='memory'").arg(fakeSize)));
            QVERIFY(q.exec("SELECT COUNT(*) FROM entries")); QVERIFY(q.next());
            records = q.value(0).toInt(); q.finish();
            // Exercise upgrading the exact schema used before scope isolation,
            // which had none of what refers to that column today.
            for (const auto* later : { "DROP INDEX link_parent", "DROP TRIGGER linked_name_changed",
                     "DROP TRIGGER linked_folder_moved" })
                QVERIFY(q.exec(later));
            QVERIFY(q.exec("ALTER TABLE entries DROP COLUMN scope"));
            QVERIFY(q.exec("ALTER TABLE roots DROP COLUMN watch_session"));
            QVERIFY(q.exec("ALTER TABLE roots DROP COLUMN needs_verify"));
            QVERIFY(q.exec("DROP TABLE cache_info"));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        auto upgraded = workFor(database, { root, external, virtualPath }, "new");
        upgraded.mountBoundaries = { external };
        upgraded.virtualRoots = { virtualPath };
        const QStringList other { external, virtualPath };
        auto result = runDirectorySizeWork(upgraded);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root, other));
        QCOMPARE(result.snapshots.value(external).totals.bytes, usage(external));
        QCOMPARE(result.snapshots.value(virtualPath).state, QString("excluded"));
        QCOMPARE(result.snapshots.value(virtualPath).totals.bytes, 0);
        QCOMPARE(result.fileStats, 0);
        QCOMPARE(result.directoryListings, 0);
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database); QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("SELECT COUNT(*) FROM entries")); QVERIFY(q.next());
            QCOMPARE(q.value(0).toInt(), records); q.finish();
            QVERIFY(q.exec("SELECT bytes FROM entries WHERE name='memory'")); QVERIFY(q.next());
            QCOMPARE(q.value(0).toLongLong(), fakeSize); q.finish();
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        write(external + "/nested/data", 53);
        upgraded.paths = { external + "/nested/data" };
        upgraded.selections[1] = { external };
        result = runDirectorySizeWork(upgraded);
        QVERIFY(result.error.isEmpty());
        const qint64 local = usage(root, other), volume = usage(external);
        QCOMPARE(result.snapshots.value(root).totals.bytes, local);
        QCOMPARE(result.snapshots.value(external).totals.bytes, volume);
        QCOMPARE(result.selections.value(1).totals.bytes, volume);
        upgraded.selections.clear();
        const auto away = temp.path() + "/disconnected";
        QVERIFY(QDir().rename(external, away));
        upgraded.paths = { external, external + "/nested/data" };
        result = runDirectorySizeWork(upgraded);
        QVERIFY(result.error.isEmpty());
        QCOMPARE(result.snapshots.value(root).totals.bytes, local);
        QCOMPARE(result.snapshots.value(external).totals.bytes, volume);
        QCOMPARE(result.snapshots.value(external).state, QString("unavailable"));
        QVERIFY(QDir().rename(away, external));
        upgraded.paths.clear();
        result = runDirectorySizeWork(upgraded);
        QCOMPARE(result.snapshots.value(root).totals.bytes, local);
        QCOMPARE(result.snapshots.value(external).totals.bytes, volume);
    }

    void mountedVolumesAreLazyUntilExplicitlyRequested()
    {
        const auto boundaries = directorySizeMountBoundaries();
        for (const auto& virtualPath : { "/proc", "/sys", "/dev", "/run" })
            QVERIFY(boundaries.contains(virtualPath));
        QTemporaryDir temp;
        const auto root = temp.path() + "/system", external = root + "/media/usb";
        write(root + "/local", 7);
        write(external + "/untouched/data", 29);
        DirectorySizeWork work;
        work.databasePath = temp.path() + "/cache/index.sqlite";
        work.session = "isolated-topology"; work.requested = { root };
        work.mountBoundaries = { external };
        work.cancelled = std::make_shared<std::atomic_bool>(false);
        work.demand = std::make_shared<std::atomic_int>(0);
        work.ioBusy = std::make_shared<std::atomic_bool>(false);
        work.progress = std::make_shared<DirectorySizeProgress>();
        work.watches = std::make_shared<DirectorySizeWatchState>();
        auto result = runDirectorySizeWork(work);
        QVERIFY(result.error.isEmpty());
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root, { external }));
        QCOMPARE(result.directoryListings, 2); // system + media; not usb or its descendants.
        work.requested = { external };
        result = runDirectorySizeWork(work);
        QVERIFY(result.error.isEmpty());
        QCOMPARE(result.snapshots.value(external).totals.bytes, usage(external));
        QVERIFY(result.snapshots.value(external).complete);
    }
    void selectionUsesKnownSubtreesAndDeduplicatesAncestors()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/nested/a", 11);
        write(root + "/nested/.hidden", 7);
        write(root + "/other/b", 3);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        bool done = false;
        DirectorySizeSnapshot selected;
        connect(
            &index, &DirectorySizeIndex::selectionReady, this, [&](quint64, const DirectorySizeSnapshot& s) {
                selected = s;
                done = true;
            });
        index.inspectSelection({ root + "/nested", root + "/nested/a", root + "/other/b" });
        QTRY_VERIFY_WITH_TIMEOUT(done, 10000);
        QVERIFY(selected.complete);
        // A selected folder counts with its own blocks, as `du nested other/b` would.
        QCOMPARE(selected.totals.bytes, usage(root + "/nested") + usage(root + "/other/b"));
        QCOMPARE(selected.totals.files, 3);
        QCOMPARE(selected.totals.folders, 1);
        QCOMPARE(work.last().at(1).toLongLong(), 0);
        done = false;
        index.inspectSelection({ root + "/nested/a", root + "/other/b" });
        QTRY_VERIFY_WITH_TIMEOUT(done, 10000);
        QCOMPARE(selected.totals.bytes, usage(root + "/nested/a") + usage(root + "/other/b"));
        QCOMPARE(selected.totals.files, 2);
    }
    void hardLinkGrowthAndMembershipHints()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/a", 10);
        QDir().mkpath(root + "/nested");
        QCOMPARE(::link(QFile::encodeName(root + "/a").constData(),
                     QFile::encodeName(root + "/nested/peer").constData()),
            0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        write(root + "/a", 17);
        index.observePaths({ root + "/a" });
        QVERIFY(wait(index, root, usage(root)));
        // Removing a category/index membership is only a hint. A file that
        // still exists on disk must keep its contribution to the total.
        index.observePaths({ root + "/nested/peer" });
        QVERIFY(wait(index, root, usage(root)));
    }
    void unreadableRootSettles()
    {
        // admin:///root is sized as the local /root, which an unprivileged
        // process cannot list. The request must settle in a final state
        // instead of rescanning (an endlessly animated "…" in the footer).
        QTemporaryDir temp;
        const auto root = temp.path() + "/locked";
        write(root + "/secret", 11);
        QVERIFY(QFile::setPermissions(root, QFileDevice::Permissions()));
        // Root (CI containers) bypasses file permissions, so the folder
        // stays listable and there is nothing to deny.
        if (!QDir(root).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System).isEmpty()) {
            QFile::setPermissions(root, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);
            QSKIP("Permissions are not enforced for this user (running as root).");
        }
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        int changes = 0;
        connect(&index, &DirectorySizeIndex::snapshotChanged, this,
                [&](const QString& path) { if (path == root) ++changes; });
        index.request(root);
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy() && !index.snapshot(root).calculating, 10000);
        const int settled = changes;
        // What the footer does on every refresh/visibility change.
        for (int i = 0; i < 5; ++i) {
            index.request(root);
            QTest::qWait(300);
        }
        const auto s = index.snapshot(root);
        const auto restore = qScopeGuard([&] {
            QFile::setPermissions(root, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);
        });
        QVERIFY(!s.calculating);
        QCOMPARE(s.state, QString("denied"));
        QVERIFY(!s.complete && !s.available);
        QCOMPARE(changes, settled); // repeated footer requests do not rescan
        index.request(root, true);  // an explicit refresh still re-checks
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy() && !index.snapshot(root).calculating, 10000);
        QVERIFY(changes > settled);
        QCOMPARE(index.snapshot(root).state, QString("denied"));
    }
    void unavailableRootAndRecovery()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", away = temp.path() + "/disconnected";
        write(root + "/nested/data", 19);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        const qint64 size = usage(root);
        QVERIFY(QDir().rename(root, away));
        index.observeDirectory(root);
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy() && index.snapshot(root).state == "unavailable", 10000);
        auto snapshot = index.snapshot(root);
        QCOMPARE(snapshot.state, QString("unavailable"));
        QVERIFY(snapshot.available);
        QCOMPARE(snapshot.totals.bytes, size);
        QVERIFY(!snapshot.complete);
        QVERIFY(QDir().rename(away, root));
        index.request(root, true);
        QVERIFY(wait(index, root, usage(root)));
    }
    void watchLimitsAndForcedVerification()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/nested/data", 4);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite", nullptr, 0);
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QCOMPARE(index.snapshot(root).state, QString("cached"));
        write(root + "/nested/data", 16);
        index.verifyAll();
        QVERIFY(wait(index, root, usage(root)));
        QCOMPARE(index.snapshot(root).state, QString("cached"));
    }
    void corruptCacheRecovery()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/data", 23);
        write(database, 100);
        DirectorySizeIndex index(database);
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QCOMPARE(QDir(temp.path() + "/cache").entryList({ "*.corrupt-*" }, QDir::Files).size(), 1);
    }
    void largeTreeIncrementalAndChangesDuringScan()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", seed = temp.path() + "/seed";
        write(seed, 1);
        QDir().mkpath(root + "/bulk");
        for (int i = 0; i < 30000; ++i)
            QCOMPARE(::link(QFile::encodeName(seed).constData(),
                         QFile::encodeName(root + "/bulk/item-" + QString::number(i)).constData()),
                0);
        write(root + "/target", 10);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject initialTransfer;
        index.setIoBusy(&initialTransfer, true);
        bool changed = false;
        connect(&index, &DirectorySizeIndex::snapshotChanged, this, [&](const QString& path) {
            const auto s = index.snapshot(path);
            if (!changed && s.calculating && s.totals.files > 1000) {
                changed = true;
                write(root + "/added", 64);
                QVERIFY(QFile::remove(root + "/bulk/item-0"));
                index.observePaths({root + "/bulk/item-0"});
                index.setIoBusy(&initialTransfer, false);
            }
        });
        QElapsedTimer clock;
        clock.start();
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(waitForUsage(index, root, 30000));
        QVERIFY(changed);
        qInfo() << "30k initial scan with concurrent updates:" << clock.elapsed() << "ms";
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        write(root + "/target", 14);
        index.observePaths({ root + "/target" });
        QVERIFY(wait(index, root, usage(root)));
        qint64 stats = 0, listings = 0;
        for (const auto& event : work) {
            stats += event.at(0).toLongLong();
            listings += event.at(1).toLongLong();
        }
        QCOMPARE(listings, 0);
        QVERIFY(stats <= 2);
        qInfo() << "Single-file growth:" << stats << "file stats," << listings << "directory listings";
        work.clear();
        write(root + "/bulk/new-file", 5);
        index.observePaths({root + "/bulk/new-file"});
        index.observePaths({root + "/bulk/new-file"});
        QVERIFY(wait(index, root, usage(root)));
        for (const auto& event : work)
            QCOMPARE(event.at(1).toLongLong(), 0);
        QVERIFY(QFile::remove(root + "/bulk/new-file"));
        index.observePaths({root + "/bulk/new-file"});
        QVERIFY(wait(index, root, usage(root)));
        QObject transfer;
        index.setIoBusy(&transfer, true);
        const qint64 unchanged = usage(root); // walked here, outside the measured time
        rusage before { }, after { };
        ::getrusage(RUSAGE_SELF, &before);
        clock.restart();
        index.request(root, true);
        QVERIFY(wait(index, root, unchanged, 30000));
        const auto throttled = clock.elapsed();
        ::getrusage(RUSAGE_SELF, &after);
        const double cpu = (after.ru_utime.tv_sec - before.ru_utime.tv_sec)
            + (after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1e6
            + (after.ru_stime.tv_sec - before.ru_stime.tv_sec)
            + (after.ru_stime.tv_usec - before.ru_stime.tv_usec) / 1e6;
        QVERIFY(cpu < throttled / 1000.0 * 0.35);
        index.foregroundDemand()->fetch_add(1);
        clock.restart();
        index.request(root, true);
        QVERIFY(wait(index, root, unchanged, 30000));
        QVERIFY(clock.elapsed() < throttled * 0.75 + 100);
        index.foregroundDemand()->fetch_sub(1);
        index.setIoBusy(&transfer, false);
        qInfo() << "Transfer-priority scan:" << throttled << "ms," << cpu
                << "CPU seconds; foreground boost:" << clock.elapsed() << "ms";
    }
    void explicitAliasUsesTheSameRecord()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", alias = temp.path() + "/alias";
        write(root + "/nested/data", 7);
        QCOMPARE(::symlink(QFile::encodeName(root).constData(), QFile::encodeName(alias).constData()), 0);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite", nullptr, 0);
        index.retain(this, alias);
        index.request(alias);
        QVERIFY(wait(index, alias, usage(root)));
        write(alias + "/nested/data", 19);
        index.observePaths({ alias + "/nested/data" });
        QVERIFY(wait(index, alias, usage(root)));
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        index.request(root + "/nested");
        QVERIFY(wait(index, root + "/nested", usage(root + "/nested")));
        QCOMPARE(work.last().at(1).toLongLong(), 0);
    }
    void replacedDirectoryPublishesCurrentContents()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", child = root + "/nested";
        write(child + "/old", 7);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QObject childReader; index.retain(&childReader, child);
        index.setWatchedDirectories(&childReader, {child});
        index.request(child);
        QVERIFY(wait(index, child, usage(child)));
        QVERIFY(QDir().rename(child, temp.path() + "/old-directory"));
        write(child + "/replacement", 29);
        index.observePaths({ child });
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(wait(index, child, usage(child)));
        QCOMPARE(index.snapshot(child).totals.files, 1);
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 2, 10000);
        write(child + "/replacement", 41);
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(wait(index, child, usage(child)));
    }
    void privateDatabaseIsCountedWithoutFeedback()
    {
        QTemporaryDir temp;
        const auto root = temp.path();
        write(root + "/data", 13);
        DirectorySizeIndex index(root + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        const auto independent = scanDirectorySize(root, std::make_shared<std::atomic_bool>(false),
            std::make_shared<std::atomic_int>(1), std::make_shared<DirectorySizeProgress>(), false);
        QCOMPARE(index.snapshot(root).totals.bytes, independent.bytes);
        QCOMPARE(index.snapshot(root).totals.files, independent.files);
        QCOMPARE(index.snapshot(root).totals.folders, independent.folders);
        bool done = false;
        DirectorySizeSnapshot selected;
        connect(
            &index, &DirectorySizeIndex::selectionReady, this, [&](quint64, const DirectorySizeSnapshot& s) {
                selected = s;
                done = true;
            });
        index.inspectSelection({ root + "/cache", root + "/data" });
        QTRY_VERIFY_WITH_TIMEOUT(done, 10000);
        // Everything inside the folder, without the folder's own blocks.
        QCOMPARE(selected.totals.bytes, index.snapshot(root).totals.bytes - own(root));
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        QTest::qWait(750);
        QCOMPARE(work.count(), 0);
        QVERIFY(!index.busy());
    }
    void stoppedSelectionAndCacheErrorsFinish()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/data", 11);
        {
            DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
            QSignalSpy results(&index, &DirectorySizeIndex::selectionReady);
            const auto id = index.inspectSelection({ root });
            index.cancelSelection(id);
            QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
            QCOMPARE(results.count(), 0);
        }
        write(temp.path() + "/blocked", 1);
        DirectorySizeIndex broken(temp.path() + "/blocked/index.sqlite");
        broken.request(root);
        QTRY_VERIFY_WITH_TIMEOUT(!broken.busy(), 10000);
        QCOMPARE(broken.snapshot(root).state, QString("error"));
        QVERIFY(!broken.snapshot(root).calculating);
        QVERIFY(!broken.snapshot(root).complete);
        QVERIFY(!broken.snapshot(root).error.isEmpty());
    }
    void idleDoesNotPollOrRescan()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/data", 5);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        rusage before { }, after { };
        const auto diskIo = [] {
            QHash<QByteArray,qint64> values;
            QFile io("/proc/self/io");
            if (io.open(QIODevice::ReadOnly)) for (const auto& line : io.readAll().split('\n')) {
                const auto parts=line.split(':');
                if(parts.size()==2) values[parts[0]]=parts[1].trimmed().toLongLong();
            }
            return values;
        };
        const auto ioBefore=diskIo();
        ::getrusage(RUSAGE_SELF, &before);
        QTest::qWait(1000);
        ::getrusage(RUSAGE_SELF, &after);
        const double cpu = (after.ru_utime.tv_sec - before.ru_utime.tv_sec)
            + (after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1e6
            + (after.ru_stime.tv_sec - before.ru_stime.tv_sec)
            + (after.ru_stime.tv_usec - before.ru_stime.tv_usec) / 1e6;
        const auto ioAfter=diskIo();
        qInfo() << "1s idle CPU:" << cpu << "seconds; physical I/O bytes read/write:"
                << ioAfter.value("read_bytes")-ioBefore.value("read_bytes")
                << ioAfter.value("write_bytes")-ioBefore.value("write_bytes")
                << "; peak RSS KiB:" << after.ru_maxrss << "; watches:" << index.activeWatchCount();
        QVERIFY(cpu < 0.08);
        QCOMPARE(work.count(), 0);
    }
    void activeReadersSurviveCacheEviction()
    {
        QTemporaryDir temp;
        const auto pinned = temp.path() + "/root-0";
        write(pinned + "/data", 1);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject consumer;
        index.retain(&consumer, pinned);
        QVERIFY(index.request(pinned));
        QVERIFY(wait(index, pinned, usage(pinned)));
        for (int start = 1; start < 70; start += 16) {
            for (int i = start; i < qMin(start + 16, 70); ++i) {
                const auto path = temp.path() + "/root-" + QString::number(i);
                write(path + "/data", 1);
                QVERIFY(index.request(path));
            }
            QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        }
        QVERIFY(index.snapshot(pinned).available);
        write(pinned + "/data", 9);
        index.observePaths({ pinned + "/data" });
        QVERIFY(wait(index, pinned, usage(pinned)));
        // A directory evicted from the GUI cache remains in the disk index.
        // Hints invalidate hidden records without keeping a recursive watch alive.
        const auto evicted = temp.path() + "/root-1";
        QVERIFY(!index.snapshot(evicted).available);
        write(evicted + "/data", 23);
        index.observePaths({ evicted + "/data" });
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        QVERIFY(index.request(evicted));
        QVERIFY(wait(index, evicted, usage(evicted)));
        qint64 checked = 0; for (const auto& event : work) checked += event.at(0).toLongLong();
        QVERIFY(checked > 0); // verify hidden data only when requested
    }
    void eventLossInvalidatesHiddenTreesWithoutScanningThem()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files";
        write(root + "/deep/data", 10);
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        QObject reader;
        index.retain(&reader, root); index.request(root);
        QVERIFY(wait(index, root, usage(root))); index.release(&reader);
        write(root + "/deep/data", 23);
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        index.verifyAll();
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        QVERIFY(!index.snapshot(root).complete);
        for (const auto& event : work) {
            QCOMPARE(event.at(0).toLongLong(), 0);
            QCOMPARE(event.at(1).toLongLong(), 0);
        }
        index.retain(&reader, root); index.request(root);
        QVERIFY(wait(index, root, usage(root)));
    }
    void remountedVolumeWithNewDeviceKeepsItsCachedTree()
    {
        // FUSE/CIFS/sshfs and re-enumerated USB disks get a new st_dev on each
        // (auto)mount. That must not erase and rescan the whole volume.
        QTemporaryDir temp;
        const auto volume = temp.path() + "/mnt/disk", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 20; ++i)
            write(volume + "/folder-" + QString::number(i) + "/data", 10);
        auto work = workFor(database, {volume}, "first");
        work.mountBoundaries = {volume};
        auto result = runDirectorySizeWork(work);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(volume).totals.bytes, usage(volume));
        const auto connection = QStringLiteral("remount-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("UPDATE entries SET device='987654' WHERE kind=1 AND scope=0 AND name LIKE 'folder-%'"));
            QVERIFY(q.exec("UPDATE entries SET device='987654' WHERE name='disk'"));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        work.session = "after-remount";
        work.requested = {volume + "/folder-3", volume};
        result = runDirectorySizeWork(work);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(volume).state == QString("unavailable"), false);
        QCOMPARE(result.snapshots.value(volume).totals.bytes, usage(volume));
        QCOMPARE(result.snapshots.value(volume + "/folder-3").totals.bytes, usage(volume + "/folder-3"));
        QCOMPARE(result.directoryListings, 0);
    }
    void interruptedRootReusesCompleteSubtreesFromEarlierSessions()
    {
        // A scan cancelled by navigation leaves its root incomplete. The next
        // session must list only that root, not walk every cached subtree.
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 20; ++i)
            write(root + "/folder-" + QString::number(i) + "/nested/data", 3);
        auto work = workFor(database, {root}, "first");
        QVERIFY(runDirectorySizeWork(work).error.isEmpty());
        const auto connection = QStringLiteral("interrupted-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("UPDATE entries SET known=0,unknowns=unknowns+1 WHERE name='files'"));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        work.session = "second";
        const auto result = runDirectorySizeWork(work);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QVERIFY(result.snapshots.value(root).complete);
        QCOMPARE(result.directoryListings, 1);
    }
    void interruptedVerificationResumesAcrossRestarts()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 10; ++i) {
            write(root + "/done/file-" + QString::number(i), 1);
            write(root + "/todo/file-" + QString::number(i), 1);
        }
        auto work = workFor(database, {root}, "first");
        work.invalidateAll = true; // starts a verification epoch
        QVERIFY(runDirectorySizeWork(work).error.isEmpty());
        const auto connection = QStringLiteral("resume-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("SELECT value FROM cache_info WHERE key='verification-epoch'") && q.next());
            const QString epoch = q.value(0).toString();
            q.finish();
            QVERIFY(!epoch.isEmpty());
            // A previous launch finished "done" before being interrupted.
            QVERIFY(q.exec("UPDATE roots SET needs_verify=2"));
            QVERIFY(q.exec("UPDATE entries SET verified='' WHERE name IN ('files','todo')"));
            QVERIFY(q.exec(QString("UPDATE entries SET verified='tree:%1:previous-launch' WHERE name='done'").arg(epoch)));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        work.session = "next-launch";
        work.invalidateAll = false;
        const auto result = runDirectorySizeWork(work);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(result.fileStats, 10); // only the unfinished "todo" subtree
    }
    // Moving thousands of search results touches thousands of directories at
    // once. Those hints must stay per-directory: escalating to a full
    // verification re-walked every cached tree (millions of entries) on the
    // next launches.
    void wideOperationsDoNotForceFullVerification()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        const int folders = 5000;
        QStringList paths;
        for (int i = 0; i < folders; ++i) {
            const auto file = root + "/d" + QString::number(i) + "/f";
            write(file, 1);
            paths << file;
        }
        {
            DirectorySizeIndex index(database);
            QObject reader;
            index.retain(&reader, root);
            index.request(root);
            QVERIFY(wait(index, root, usage(root), 60000));
            index.release(&reader);
            write(root + "/d1234/f", 5);
            QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
            index.observePaths(paths);
            QVERIFY(work.wait(30000));
        }
        const auto connection = QStringLiteral("wide-operation-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.prepare("SELECT needs_verify FROM roots WHERE path=?"));
            q.addBindValue(root);
            QVERIFY(q.exec() && q.next());
            QVERIFY2(q.value(0).toInt() < 2, "A wide operation forced a full verification walk");
            q.finish();
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        // The hints alone still bring the changed directory up to date.
        DirectorySizeIndex index(database);
        QObject reader;
        index.retain(&reader, root);
        index.request(root);
        QVERIFY(wait(index, root, usage(root), 60000));
    }
    void legacyFullVerificationFlagsDoNotWalkTrees()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 10; ++i)
            write(root + "/folder/file-" + QString::number(i), 1);
        auto work = workFor(database, {root}, "first");
        QVERIFY(runDirectorySizeWork(work).error.isEmpty());
        const auto connection = QStringLiteral("legacy-verify-fixture");
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
            db.setDatabaseName(database);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("DELETE FROM cache_info WHERE key='verification-epoch'"));
            QVERIFY(q.exec("UPDATE roots SET needs_verify=2"));
            db.close();
        }
        QSqlDatabase::removeDatabase(connection);
        work.session = "upgraded";
        const auto result = runDirectorySizeWork(work);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(result.fileStats, 0);
    }
    void reopeningACachedTreeFindsDeepExternalChanges()
    {
        // Only the visible directory is watched. Entries removed or created
        // deeper in the tree by another program (a shell, another file
        // manager, a build) used to stay in the cached total forever.
        QTemporaryDir temp;
        const auto root = temp.path() + "/project", database = temp.path() + "/cache/index.sqlite";
        write(root + "/keep", 5);
        write(root + "/build/run-1/image.raw", 1000);
        write(root + "/build/run-1/log", 20);
        write(root + "/build/run-2/image.raw", 3000);
        write(root + "/src/deep/a/b/c/file", 7);
        write(root + "/src/replaced/old", 400);
        auto first = workFor(database, {root}, "first");
        const qint64 original = usage(root), keepBefore = own(root + "/keep");
        QCOMPARE(runDirectorySizeWork(first).snapshots.value(root).totals.bytes, original);

        QVERIFY(QFile::remove(root + "/build/run-1/image.raw"));          // deleted in a terminal
        QVERIFY(QDir(root + "/build/run-2").removeRecursively());         // whole run removed
        write(root + "/src/deep/a/b/c/new", 11);                          // created by a build
        QVERIFY(QDir(root + "/src/replaced").removeRecursively());        // directory replaced
        write(root + "/src/replaced/fresh", 2);
        write(root + "/keep", 6);                                         // changed in place (same directory entry)

        // Without a comparison the cached total is returned unchanged.
        auto cached = workFor(database, {root}, "second");
        const auto stale = runDirectorySizeWork(cached);
        QVERIFY(usage(root) < original);
        QCOMPARE(stale.snapshots.value(root).totals.bytes, original);

        // Large trees compare directory timestamps only: one stat per cached
        // directory, a listing for each changed one, no stat of other files.
        auto structure = workFor(database, {root}, "third");
        structure.reconcile = {root};
        structure.exactFiles = 0;
        const auto walked = runDirectorySizeWork(structure);
        QVERIFY2(walked.error.isEmpty(), qPrintable(walked.error));
        QVERIFY(walked.reconciled.contains(root));
        // Everything that is there now; only "keep", changed in place, still has its old size.
        const qint64 structural = usage(root) - own(root + "/keep") + keepBefore;
        QVERIFY(structural != usage(root));
        QCOMPARE(walked.snapshots.value(root).totals.bytes, structural);
        QCOMPARE(walked.snapshots.value(root).totals.files, 5);
        QVERIFY2(walked.directoryListings <= 5, qPrintable(QString::number(walked.directoryListings)));
        QVERIFY2(walked.fileStats <= 8, qPrintable(QString::number(walked.fileStats)));

        // An unchanged tree costs directory stats only.
        auto again = workFor(database, {root}, "fourth");
        again.reconcile = {root};
        again.exactFiles = 0;
        const auto quiet = runDirectorySizeWork(again);
        QCOMPARE(quiet.directoryListings, 0);
        QCOMPARE(quiet.fileStats, 0);
        QVERIFY(quiet.directoryStats >= 8);
        QCOMPARE(quiet.snapshots.value(root).totals.bytes, structural);

        // Small trees are checked file by file and are exact.
        auto exact = workFor(database, {root}, "fifth");
        exact.reconcile = {root};
        const auto precise = runDirectorySizeWork(exact);
        QVERIFY2(precise.error.isEmpty(), qPrintable(precise.error));
        QCOMPARE(precise.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(precise.directoryListings, 0);
    }
    void explicitRefreshVerifiesAnAlreadyVerifiedTree()
    {
        // The verification epoch outlives sessions. Refresh used to skip
        // every directory verified once in it, so it never found anything.
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/nested/deep/data", 10);
        write(root + "/top", 1);
        const qint64 before = usage(root);
        QCOMPARE(runDirectorySizeWork(workFor(database, {root}, "first")).snapshots.value(root).totals.bytes, before);
        auto verify = workFor(database, {root}, "second");
        verify.verify = {root};
        QCOMPARE(runDirectorySizeWork(verify).snapshots.value(root).totals.bytes, before);
        write(root + "/nested/deep/data", 500); // same entry: no directory timestamp changes
        QVERIFY(usage(root) > before);
        auto refresh = workFor(database, {root}, "third");
        refresh.verify = {root};
        const auto result = runDirectorySizeWork(refresh);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
    }
    void reusedInodeNumbersAreNotHardLinks()
    {
        // ext4 hands the inode number of a deleted file to the next new one.
        // A stale record carrying that number is not another name of the new
        // file, and must not inherit its size. (A rename the index was not
        // told about reproduces the same state on any filesystem.)
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/a/script", 10);
        QDir().mkpath(root + "/b");
        write(root + "/a/linked", 30);
        QCOMPARE(::link(QFile::encodeName(root + "/a/linked").constData(),
                     QFile::encodeName(root + "/b/peer").constData()), 0);
        // "linked" and "peer" are one file: counted once.
        QCOMPARE(runDirectorySizeWork(workFor(database, {root}, "first")).snapshots.value(root).totals.bytes, usage(root));

        const qint64 script = own(root + "/a/script");
        QVERIFY(QFile::rename(root + "/a/script", root + "/b/image.raw"));
        write(root + "/b/image.raw", 5000);
        auto hint = workFor(database, {root}, "second");
        hint.paths = {root + "/b/image.raw"};
        const auto grown = runDirectorySizeWork(hint);
        QVERIFY2(grown.error.isEmpty(), qPrintable(grown.error));
        // The stale "script" record keeps its own size until its directory is
        // compared. It must not take the size of "image.raw", whose inode it names.
        QCOMPARE(grown.snapshots.value(root).totals.bytes, usage(root) + script);

        // A real hard link whose other name vanished unnoticed: the record of
        // the missing name is stale as well and is left alone. It names the
        // same file as "linked", so it adds nothing to the total either way.
        QVERIFY(QFile::rename(root + "/b/peer", root + "/b/renamed"));
        write(root + "/a/linked", 100);
        auto link = workFor(database, {root}, "third");
        link.paths = {root + "/a/linked"};
        const auto linked = runDirectorySizeWork(link);
        QVERIFY2(linked.error.isEmpty(), qPrintable(linked.error));
        QCOMPARE(linked.snapshots.value(root).totals.bytes, usage(root) + script);

        auto reconcile = workFor(database, {root}, "fourth");
        reconcile.reconcile = {root};
        const auto exact = runDirectorySizeWork(reconcile);
        QVERIFY2(exact.error.isEmpty(), qPrintable(exact.error));
        QCOMPARE(exact.snapshots.value(root).totals.bytes, usage(root));
    }
    void visibleDirectoriesAreComparedAgainOnReturn()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/nested/deep/big", 900);
        write(root + "/nested/deep/small", 3);
        DirectorySizeIndex index(database);
        index.retain(this, root);
        index.setWatchedDirectories(this, {root});
        index.request(root);
        QVERIFY(wait(index, root, usage(root)));
        // Deleted below the watched directory: no event reaches the index.
        const qint64 full = usage(root);
        QVERIFY(QFile::remove(root + "/nested/deep/big"));
        QSignalSpy jobs(&index, &DirectorySizeIndex::workCompleted);
        index.revalidateVisible(); // just compared: repeated focus changes cost nothing
        QTest::qWait(600);
        QCOMPARE(jobs.count(), 0);
        QCOMPARE(index.snapshot(root).totals.bytes, full);
        QTest::qWait(4700);
        index.revalidateVisible();
        QVERIFY(wait(index, root, usage(root)));
        // A reader coming back to the folder triggers the same comparison.
        write(root + "/nested/deep/later", 40);
        QObject visitor;
        QTest::qWait(5100);
        index.retain(&visitor, root + "/nested");
        index.request(root + "/nested");
        QVERIFY(wait(index, root + "/nested", usage(root + "/nested")));
    }
    void sizesAreBytesOnDiskAsDuReportsThem()
    {
        // The footer shows what a folder occupies: allocated blocks of files
        // and of the directories themselves, every file once. This is what
        // `du` prints and what deleting the folder would give back.
        QTemporaryDir temp;
        const auto root = temp.path() + "/project", database = temp.path() + "/cache/index.sqlite";
        QDir().mkpath(root + "/empty/nested/deeper");
        for (int i = 0; i < 300; ++i) { // small files round up to whole blocks
            QFile file(root + "/src/unit-" + QString::number(i) + ".c");
            QDir().mkpath(root + "/src");
            QVERIFY(file.open(QIODevice::WriteOnly));
            QCOMPARE(file.write(QByteArray(1 + i % 700, 'c')), qint64(1 + i % 700));
        }
        QVERIFY(QFile(root + "/src/empty.h").open(QIODevice::WriteOnly)); // no data at all
        write(root + "/build/app", 40);
        QFile image(root + "/build/disk.raw"); // mostly hole
        QVERIFY(image.open(QIODevice::WriteOnly));
        QCOMPARE(image.write(QByteArray(8192, 'd')), qint64(8192));
        QVERIFY(image.resize(qint64(4) << 30));
        image.close();
        // One file under three names inside the tree, and one name outside it.
        QDir().mkpath(root + "/target/deps");
        write(root + "/target/deps/libcore.rlib", 25);
        for (const auto& name : QStringList { root + "/target/libcore.rlib", root + "/build/libcore.rlib", temp.path() + "/outside.rlib" })
            QCOMPARE(::link(QFile::encodeName(root + "/target/deps/libcore.rlib").constData(),
                         QFile::encodeName(name).constData()), 0);
        QCOMPARE(::symlink("build/app", QFile::encodeName(root + "/app").constData()), 0);
        QCOMPARE(::mkfifo(QFile::encodeName(root + "/pipe").constData(), 0600), 0);

        const auto result = runDirectorySizeWork(workFor(database, {root, root + "/target", root + "/target/deps"}, "first"));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        const qint64 total = result.snapshots.value(root).totals.bytes;
        QCOMPARE(total, usage(root));
        QCOMPARE(result.snapshots.value(root).totals.files, 300 + 1 + 2 + 3);
        // "target" holds two names of the library: once. "deps" holds one: in full.
        QCOMPARE(result.snapshots.value(root + "/target").totals.bytes, usage(root + "/target"));
        QCOMPARE(result.snapshots.value(root + "/target/deps").totals.bytes, usage(root + "/target/deps"));
        QVERIFY(result.snapshots.value(root + "/target").totals.bytes
            < own(root + "/target/deps/libcore.rlib") * 2);
        // Far from the logical size (4 GiB image), and not the sum of names.
        QVERIFY(total < (qint64(1) << 30));
        // The reader that restores a cached total reports the same number.
        const auto cached = readDirectorySizeSnapshots(workFor(database, {root, root + "/target"}, "reader"));
        QVERIFY2(cached.error.isEmpty(), qPrintable(cached.error));
        QCOMPARE(cached.snapshots.value(root).totals.bytes, total);
        QCOMPARE(cached.snapshots.value(root + "/target").totals.bytes, usage(root + "/target"));
        // So does the scan used where there is no index.
        const auto direct = scanDirectorySize(root, std::make_shared<std::atomic_bool>(false),
            std::make_shared<std::atomic_int>(1), std::make_shared<DirectorySizeProgress>(), false);
        QCOMPARE(direct.bytes, total);
        QCOMPARE(direct.files, result.snapshots.value(root).totals.files);

        // And `du` itself, where it is installed.
        QProcess du;
        du.start(QStringLiteral("du"), { QStringLiteral("-s"), QStringLiteral("-B1"), root });
        if (du.waitForStarted(3000) && du.waitForFinished(20000) && du.exitCode() == 0)
            QCOMPARE(total, du.readAllStandardOutput().split('\t').value(0).trimmed().toLongLong());
        else
            qInfo() << "du is not available; compared with the test's own block count only";
    }
    void namesOfOneFileAreCountedOnceHoweverTheyAppear()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        write(root + "/a/original", 50);
        write(root + "/b/other", 3);
        QCOMPARE(runDirectorySizeWork(workFor(database, {root}, "first")).snapshots.value(root).totals.bytes, usage(root));
        const qint64 single = usage(root);

        // A second name appears in another directory. Only that name is
        // reported; "original" was recorded while it was the file's only name
        // and nothing looks at its directory again.
        QCOMPARE(::link(QFile::encodeName(root + "/a/original").constData(),
                     QFile::encodeName(root + "/b/copy").constData()), 0);
        auto hint = workFor(database, {root, root + "/a", root + "/b"}, "second");
        hint.paths = {root + "/b/copy"};
        auto result = runDirectorySizeWork(hint);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.files, 3);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QVERIFY(usage(root) - single < own(root + "/a/original")); // no second copy
        // Each directory on its own holds the file in full.
        QCOMPARE(result.snapshots.value(root + "/a").totals.bytes, usage(root + "/a"));
        QCOMPARE(result.snapshots.value(root + "/b").totals.bytes, usage(root + "/b"));

        // The file grows: once, wherever it is looked at from.
        write(root + "/a/original", 80);
        auto grown = workFor(database, {root, root + "/b"}, "third");
        grown.paths = {root + "/a/original"};
        result = runDirectorySizeWork(grown);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(result.snapshots.value(root + "/b").totals.bytes, usage(root + "/b"));

        // One name is removed: the other still occupies the blocks.
        QVERIFY(QFile::remove(root + "/a/original"));
        auto removed = workFor(database, {root}, "fourth");
        removed.paths = {root + "/a/original"};
        result = runDirectorySizeWork(removed);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QVERIFY(usage(root) > own(root + "/b/copy"));

        // A selection counts each selected folder the same way.
        QCOMPARE(::link(QFile::encodeName(root + "/b/copy").constData(),
                     QFile::encodeName(root + "/b/again").constData()), 0);
        auto selection = workFor(database, {root}, "fifth");
        selection.paths = {root + "/b/again"};
        selection.selections[7] = {root + "/b", root + "/a"};
        result = runDirectorySizeWork(selection);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.selections.value(7).totals.bytes, usage(root + "/b") + usage(root + "/a"));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
    }
    void keptAnswerAboutSharedNamesFollowsEveryChangeOfThem()
    {
        // What a tree holds twice is worked out once and kept. It must be
        // worked out again whenever such a name changes, even when the tree's
        // total and its number of such names end up the same, and must not be
        // for the ordinary files that change all the time.
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        const auto counter = [&] {
            const QString connection = "linked-names-counter";
            qint64 value = -1;
            {
                auto db = QSqlDatabase::addDatabase("QSQLITE", connection);
                db.setDatabaseName(database);
                if (db.open()) {
                    QSqlQuery q(db);
                    if (q.exec("SELECT value FROM cache_info WHERE key='linked-names'") && q.next())
                        value = q.value(0).toLongLong();
                }
                db.close();
            }
            QSqlDatabase::removeDatabase(connection);
            return value;
        };
        const auto link = [](const QString& from, const QString& to) {
            return ::link(QFile::encodeName(from).constData(), QFile::encodeName(to).constData()) == 0;
        };
        // "x" has two names in the tree and one outside; "z" is outside for now.
        write(root + "/a/x1", 8);
        write(temp.path() + "/z0", 8);
        QDir().mkpath(root + "/b");
        QVERIFY(link(root + "/a/x1", root + "/b/x2"));
        QVERIFY(link(root + "/a/x1", temp.path() + "/x3"));
        write(root + "/plain", 2);
        auto result = runDirectorySizeWork(workFor(database, {root}, "first"));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        const qint64 twice = own(root + "/a/x1");
        QVERIFY(twice > 0);

        // An ordinary file changes: nothing about shared names is recounted.
        const qint64 before = counter();
        QVERIFY(before >= 0);
        write(root + "/plain", 5);
        write(root + "/b/other", 3);
        auto plain = workFor(database, {root}, "second");
        plain.paths = {root + "/plain", root + "/b/other"};
        result = runDirectorySizeWork(plain);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(counter(), before);

        // One name of "x" goes and a name of "z" arrives: as many such names
        // and as many bytes recorded as before, but nothing is held twice now.
        const qint64 held = usage(root);
        QVERIFY(QFile::remove(root + "/b/x2"));
        QVERIFY(link(temp.path() + "/z0", root + "/b/z1"));
        QCOMPARE(usage(root), held + twice);
        auto swapped = workFor(database, {root}, "third");
        swapped.paths = {root + "/b/x2", root + "/b/z1"};
        result = runDirectorySizeWork(swapped);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QVERIFY(counter() > before);
        // The reader of cached totals agrees, before and after a writer kept the answer.
        const auto cached = readDirectorySizeSnapshots(workFor(database, {root}, "reader"));
        QCOMPARE(cached.snapshots.value(root).totals.bytes, usage(root));

        // A folder holding such names is removed with everything in it.
        QVERIFY(link(temp.path() + "/z0", root + "/a/z2"));
        auto again = workFor(database, {root}, "fourth");
        again.paths = {root + "/a/z2"};
        QCOMPARE(runDirectorySizeWork(again).snapshots.value(root).totals.bytes, usage(root));
        QVERIFY(QDir(root + "/b").removeRecursively());
        auto removed = workFor(database, {root}, "fifth");
        removed.paths = {root + "/b"};
        result = runDirectorySizeWork(removed);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        QCOMPARE(readDirectorySizeSnapshots(workFor(database, {root}, "reader")).snapshots.value(root).totals.bytes,
            usage(root));
    }
    void directoriesCountTheirOwnBlocks()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/files", database = temp.path() + "/cache/index.sqlite";
        for (int i = 0; i < 40; ++i)
            QVERIFY(QDir().mkpath(root + "/level/folder-" + QString::number(i) + "/inner"));
        auto result = runDirectorySizeWork(workFor(database, {root}, "first"));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.files, 0);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        if (own(root) == 0)
            qInfo() << "This filesystem gives directories no blocks of their own (tmpfs);"
                    << "set TMPDIR to a disk filesystem to exercise them";
        // A directory that grows (thousands of entries) is followed.
        const qint64 before = own(root + "/level");
        for (int i = 0; i < 3000; ++i)
            QVERIFY(QFile(root + "/level/a-rather-long-file-name-to-fill-directory-blocks-" + QString::number(i))
                        .open(QIODevice::WriteOnly));
        auto grown = workFor(database, {root}, "second");
        grown.reconcile = {root};
        grown.exactFiles = 0; // by directories only, as for large trees
        result = runDirectorySizeWork(grown);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
        if (before > 0)
            QVERIFY(own(root + "/level") > before);
        QVERIFY(QDir(root + "/level").removeRecursively());
        auto emptied = workFor(database, {root}, "third");
        emptied.reconcile = {root};
        result = runDirectorySizeWork(emptied);
        QCOMPARE(result.snapshots.value(root).totals.bytes, usage(root));
    }
    void directScanMatchesDuAndTheIndex()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/tree";
        for (int i = 0; i < 300; ++i)
            write(root + QString("/a%1/b%2/c/file-%3").arg(i % 7).arg(i % 31).arg(i), i % 5);
        write(root + "/.hidden/.data", 9);
        write(temp.path() + "/outside", 50);
        // One file under three names, a sparse file and links.
        const auto link = [](const QString& from, const QString& to) {
            return ::link(QFile::encodeName(from).constData(), QFile::encodeName(to).constData()) == 0;
        };
        QVERIFY(link(root + "/.hidden/.data", root + "/second"));
        QVERIFY(link(root + "/.hidden/.data", root + "/a1/third"));
        { QFile sparse(root + "/sparse"); QVERIFY(sparse.open(QIODevice::WriteOnly) && sparse.resize(1 << 30)); }
        QVERIFY(QFile::link(root, root + "/loop"));
        QVERIFY(QFile::link(temp.path() + "/outside", root + "/elsewhere"));
        // A path longer than PATH_MAX, reached the only way it can be.
        const QByteArray part(200, 'd');
        const QByteArray start = QFile::encodeName(root);
        int directory = ::open(start.constData(), O_RDONLY | O_DIRECTORY);
        for (int depth = 0; depth < 25 && directory >= 0; ++depth) {
            QCOMPARE(::mkdirat(directory, part.constData(), 0755), 0);
            const int next = ::openat(directory, part.constData(), O_RDONLY | O_DIRECTORY);
            ::close(directory);
            directory = next;
        }
        QVERIFY(directory >= 0);
        const int file = ::openat(directory, "deep", O_WRONLY | O_CREAT, 0644);
        QVERIFY(file >= 0 && ::write(file, QByteArray(12288, 'x').constData(), 12288) == 12288);
        ::close(file); ::close(directory);
        QProcess du;
        du.start("du", {"-sB1", root});
        QVERIFY(du.waitForFinished() && du.exitCode() == 0);
        const qint64 expected = du.readAllStandardOutput().split('\t').first().toLongLong();

        const auto scan = [](const QStringList& roots, const QSet<QString>& mounts, int threads) {
            return scanDiskUsage(roots, mounts, std::make_shared<std::atomic_bool>(false),
                std::make_shared<DirectorySizeProgress>(), threads);
        };
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite");
        const auto shallow = root + "/a1";
        QVERIFY(index.request(shallow));
        QVERIFY(wait(index, shallow, usage(shallow)));
        for (const int threads : {1, 2, 8, 0}) {
            const auto all = scan({root}, {}, threads);
            QVERIFY(all.complete);
            QCOMPARE(all.state, QString("ready"));
            QCOMPARE(all.bytes, expected);
            const auto one = scan({shallow}, {}, threads);
            const auto indexed = index.snapshot(shallow).totals;
            QCOMPARE(one.bytes, indexed.bytes);
            QCOMPARE(one.files, indexed.files);
            QCOMPARE(one.folders, indexed.folders);
        }
        // Selections: a covered child and a second name add nothing.
        const auto selected = scan({shallow, shallow + "/b1", root + "/second", root + "/loop"}, {}, 0);
        QCOMPARE(selected.bytes, usage(shallow) + own(root + "/loop"));
        QCOMPARE(selected.rootFolders, 1);
        // Another volume below the folder is left out, but measured on request.
        const auto volume = root + "/a2";
        QCOMPARE(scan({root + "/a1", volume}, {volume}, 0).bytes, usage(shallow) + usage(volume));
        const auto without = scan({root}, {volume}, 0);
        QCOMPARE(without.folders + 1, scan({root}, {}, 0).folders - scan({volume}, {}, 0).folders);
        QCOMPARE(scan({"/proc"}, {"/proc"}, 0).state, QString("excluded"));
        QCOMPARE(scan({root + "/missing"}, {}, 0).state, QString("unavailable"));
        if (::geteuid() != 0) {
            QVERIFY(QFile::setPermissions(root + "/a3", {}));
            const auto partial = scan({root}, {}, 0);
            QVERIFY(!partial.complete && partial.bytes > 0 && partial.bytes < expected);
            QCOMPARE(partial.state, QString("cached"));
            QCOMPARE(scan({root + "/a3"}, {}, 0).state, QString("denied"));
            QVERIFY(QFile::setPermissions(root + "/a3", QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        }
        QCOMPARE(scanDiskUsage({root}, {}, std::make_shared<std::atomic_bool>(true),
            std::make_shared<DirectorySizeProgress>()).state, QString("cancelled"));
        // QTemporaryDir cannot remove a path beyond PATH_MAX.
        QCOMPARE(QProcess::execute("rm", {"-rf", root + "/" + part}), 0);
    }
    void disabledServiceStaysIdleAndRecoversWhenEnabled()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/root", database = temp.path() + "/cache/index.sqlite";
        write(root + "/sub/data", 3);
        DirectorySizeIndex index(database);
        index.setEnabled(false);
        QObject reader;
        QSignalSpy work(&index, &DirectorySizeIndex::workCompleted);
        QSignalSpy listChanges(&index, &DirectorySizeIndex::directoryChanged);
        index.setWatchedDirectories(&reader, {root});
        QTRY_COMPARE_WITH_TIMEOUT(index.activeWatchCount(), 1, 5000);
        const auto everything = [&] {
            index.warmup(root);
            index.retain(&reader, root);
            QVERIFY(!index.request(root));
            QVERIFY(!index.request(root, true));
            QCOMPARE(index.inspectSelection({root}), quint64(0));
            index.observePaths({root + "/sub/data"});
            index.observeOperation({root + "/sub/data"}, {root});
            index.observeDirectory(root, true);
            index.observeMove(root + "/sub", root + "/moved");
            index.revalidateVisible();
            index.verifyAll();
            index.invalidateAllCached();
            write(root + "/new", 1); // a real event
        };
        everything();
        QTRY_VERIFY_WITH_TIMEOUT(listChanges.count() > 0, 5000); // file lists still hear about it
        QTest::qWait(600);
        QVERIFY(!index.busy());
        QCOMPARE(work.count(), 0);
        QVERIFY(!QFile::exists(database));

        index.setEnabled(true);
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QVERIFY(wait(index, root, usage(root)));
        // Off again: unseen changes, in place and below the visible folder.
        index.setEnabled(false);
        QVERIFY(!index.snapshot(root).available);
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 5000);
        const auto written = QFileInfo(database).lastModified();
        work.clear();
        everything();
        write(root + "/sub/data", 40);
        QTest::qWait(600);
        QCOMPARE(work.count(), 0);
        QCOMPARE(QFileInfo(database).lastModified(), written);
        index.setEnabled(true);
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QVERIFY(wait(index, root, usage(root)));

        // Switching while a scan runs: its late answer must not come through.
        for (int i = 0; i < 4000; ++i)
            write(root + QString("/many/%1/file").arg(i), 0);
        index.request(root, true);
        QTest::qWait(20);
        index.setEnabled(false);
        QVERIFY(!index.snapshot(root).available);
        index.setEnabled(true);
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QVERIFY(wait(index, root, usage(root)));
    }
    void clearingRemovesTheStoredSizesAndStartsAnew()
    {
        QTemporaryDir temp;
        const auto root = temp.path() + "/root", cache = temp.path() + "/cache";
        for (int i = 0; i < 4000; ++i)
            write(root + QString("/many/%1/file").arg(i), 0);
        write(root + "/data", 3);
        QDir().mkpath(cache);
        write(cache + "/index.sqlite.corrupt-1", 1);
        write(cache + "/unrelated", 1);
        DirectorySizeIndex index(cache + "/index.sqlite");
        QSignalSpy cleared(&index, &DirectorySizeIndex::cacheCleared);
        QObject reader;
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(index.cacheBytes() > 4096);
        index.clearCache(); // never under a running service
        QTest::qWait(50);
        QCOMPARE(cleared.count(), 0);
        // While a scan holds the database open.
        index.request(root, true);
        QTest::qWait(20);
        index.setEnabled(false);
        index.clearCache();
        QTRY_COMPARE_WITH_TIMEOUT(cleared.count(), 1, 10000);
        QCOMPARE(index.cacheBytes(), qint64(0));
        QCOMPARE(QDir(cache).entryList(QDir::Files), QStringList{"unrelated"});
        // Cleared and switched on again at once: the new scan waits its turn.
        index.setEnabled(true);
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QVERIFY(wait(index, root, usage(root)));
        index.request(root, true);
        QTest::qWait(20);
        index.setEnabled(false);
        index.clearCache();
        index.setEnabled(true);
        index.retain(&reader, root);
        QVERIFY(index.request(root));
        QTRY_COMPARE_WITH_TIMEOUT(cleared.count(), 2, 10000);
        QVERIFY(wait(index, root, usage(root)));
        QVERIFY(index.cacheBytes() > 4096);
    }
    void lostEventsInvalidateEvictedRecords()
    {
        QTemporaryDir temp;
        DirectorySizeIndex index(temp.path() + "/cache/index.sqlite", nullptr, 0);
        const auto oldest = temp.path() + "/root-0";
        for (int start = 0; start < 70; start += 16) {
            for (int i = start; i < qMin(start + 16, 70); ++i) {
                const auto path = temp.path() + "/root-" + QString::number(i);
                write(path + "/data", 1);
                QVERIFY(index.request(path));
            }
            QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        }
        QVERIFY(!index.snapshot(oldest).available);
        write(oldest + "/data", 23);
        // Simulate event loss while its persistent record is outside the LRU.
        index.verifyAll();
        QTRY_VERIFY_WITH_TIMEOUT(!index.busy(), 10000);
        QVERIFY(index.request(oldest));
        QVERIFY(wait(index, oldest, usage(oldest)));
    }
};
QTEST_GUILESS_MAIN(DirectorySizeTests)
#include "directory_size_tests.moc"
