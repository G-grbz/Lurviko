#include "gitoperations.h"
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QProcess>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <signal.h>

namespace {
QString gitProgram;
QByteArray command(const QString& root, const QStringList& args, bool ok = true)
{
    QProcess p; p.start(gitProgram, QStringList{"-c", "core.fsmonitor=false", "-C", root} + args);
    if (!p.waitForFinished(15000) || (ok && p.exitCode() != 0))
        qFatal("Fixture Git command failed: %s", p.readAllStandardError().constData());
    return p.readAllStandardOutput();
}
void writeFile(const QString& path, const QByteArray& data)
{
    QDir().mkpath(QFileInfo(path).absolutePath()); QFile f(path);
    if (!f.open(QIODevice::WriteOnly) || f.write(data) != data.size()) qFatal("Cannot create Git fixture");
}
QByteArray readFile(const QString& path) { QFile f(path); return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray(); }
void identity(const QString& root) { command(root, {"config", "user.name", "Lurviko Test"}); command(root, {"config", "user.email", "test@example.invalid"}); }
QString head(const QString& root) { return QString::fromLatin1(command(root, {"rev-parse", "HEAD"})).trimmed(); }
QString rowId(const GitOperations& api, const QString& path)
{
    for (const auto& item : api.changes()) if (item.toMap().value("path").toString() == path) return item.toMap().value("id").toString();
    return {};
}
struct Fixture {
    QTemporaryDir temp;
    QString local, remote, peer;
    Fixture() {
        local = temp.path() + "/local"; remote = temp.path() + "/remote.git"; peer = temp.path() + "/peer";
        QDir().mkpath(local); command(local, {"init", "-q", "-b", "main"}); identity(local);
        writeFile(local + "/one.txt", "one\n"); writeFile(local + "/two.txt", "two\n");
        command(local, {"add", "."}); command(local, {"commit", "-qm", "initial"});
        command(temp.path(), {"init", "--bare", "-q", remote});
        command(remote, {"symbolic-ref", "HEAD", "refs/heads/main"});
        command(local, {"remote", "add", "origin", remote}); command(local, {"push", "-qu", "origin", "main"});
        command(temp.path(), {"clone", "-q", remote, peer}); identity(peer);
    }
    void localCommit(const QString& filename, const QByteArray& bytes) {
        writeFile(local + '/' + filename, bytes); command(local, {"add", "--", filename}); command(local, {"commit", "-qm", "local"});
    }
    void remoteCommit(const QString& filename, const QByteArray& bytes) {
        writeFile(peer + '/' + filename, bytes); command(peer, {"add", "--", filename}); command(peer, {"commit", "-qm", "remote"}); command(peer, {"push", "-q"});
    }
};
}
class GitOperationsTests : public QObject {
    Q_OBJECT
    QTemporaryDir helpers;
    QString wrapper;
private slots:
    void initTestCase() {
        gitProgram = QStandardPaths::findExecutable("git"); QVERIFY(!gitProgram.isEmpty());
        wrapper = helpers.path() + "/git-wrapper";
        writeFile(wrapper, R"py(#!/usr/bin/python3
import os,sys,time,subprocess
args=sys.argv[1:]
mode=os.environ.get('LURVIKO_GIT_TEST_MODE','')
real=os.environ['LURVIKO_GIT_TEST_REAL']
if os.environ.get('LURVIKO_GIT_TEST_LOG'):
    import json
    with open(os.environ['LURVIKO_GIT_TEST_LOG'],'a') as log:log.write(json.dumps(args)+'\n')
if 'status' in args and mode=='oversized':
    sys.stdout.buffer.write(b'x'*(9*1024*1024));sys.exit(0)
if 'fetch' in args:
    if mode=='child':
        child=subprocess.Popen([sys.executable,'-c','import time;time.sleep(30)'])
        with open(os.environ['LURVIKO_GIT_TEST_CHILD'],'w') as marker:marker.write(str(child.pid))
        time.sleep(30)
    if mode=='slow-fetch':time.sleep(0.7)
    if mode=='auth':
        print("fatal: Authentication failed for 'https://secret-token@git.example.invalid/repo.git'",file=sys.stderr);sys.exit(128)
    if mode=='switch':
        directory=args[args.index('-C')+1]
        subprocess.run([real,'-C',directory,'switch','-q','other'],check=True)
    if mode in ('redirect','redirect-push'):
        directory=args[args.index('-C')+1]
        subprocess.run([real,'-C',directory,'remote','set-url']+(['--push'] if mode=='redirect-push' else [])+['origin',os.environ['LURVIKO_GIT_TEST_REDIRECT']],check=True)
if 'push' in args and mode=='reject-tag' and any('refs/tags/' in a for a in args):
    print('simulated tag push failure', file=sys.stderr);sys.exit(128)
if 'reset' in args and mode=='fail-reset':
    print('index lock failure',file=sys.stderr);sys.exit(128)
os.execv(real,[real]+args)
)py");
        QVERIFY(QFile::setPermissions(wrapper, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        qputenv("LURVIKO_GIT_TEST_REAL", gitProgram.toUtf8());
    }
    void init() { qunsetenv("LURVIKO_GIT_TEST_MODE"); qunsetenv("LURVIKO_GIT_TEST_LOG"); }
    void selectedCommitPreservesOtherStagingAndWorktree() {
        Fixture f;
        writeFile(f.local + "/one.txt", "selected current\n");
        writeFile(f.local + "/two.txt", "staged other\n"); command(f.local, {"add", "two.txt"});
        writeFile(f.local + "/two.txt", "unstaged other remains\n");
        const auto staged = command(f.local, {"show", ":two.txt"});
        const auto remoteBefore = head(f.remote);
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        const auto id = rowId(api, "one.txt"); QVERIFY(!id.isEmpty());
        QSignalSpy result(&api, &GitOperations::operationFinished);
        api.commit({id}, "Selected only\n\nBody with Turkish: ı ş ü");
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(command(f.local, {"show", "HEAD:one.txt"}), QByteArray("selected current\n"));
        QCOMPARE(command(f.local, {"show", "HEAD:two.txt"}), QByteArray("two\n"));
        QCOMPARE(command(f.local, {"show", ":two.txt"}), staged);
        QCOMPARE(readFile(f.local + "/two.txt"), QByteArray("unstaged other remains\n"));
        QCOMPARE(head(f.remote), remoteBefore);
        QCOMPARE(head(f.local), api.lastCommit());
    }
    void renamedDeletedUntrackedAndRecreatedSource() {
        Fixture f;
        command(f.local, {"mv", "one.txt", "renamed.txt"});
        writeFile(f.local + "/one.txt", "unselected recreated source\n");
        QVERIFY(QFile::remove(f.local + "/two.txt"));
        writeFile(f.local + "/new file\nı.txt", "new\n");
        GitOperations api; api.setContext(f.local); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QStringList ids{rowId(api, "renamed.txt"), rowId(api, "two.txt"), rowId(api, "new file\nı.txt")};
        for (const auto& id : ids) QVERIFY(!id.isEmpty());
        QSignalSpy result(&api, &GitOperations::operationFinished); api.commit(ids, "Rename/delete/add selected files");
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(readFile(f.local + "/one.txt"), QByteArray("unselected recreated source\n"));
        const auto tree = command(f.local, {"ls-tree", "--name-only", "HEAD"});
        QVERIFY(!tree.contains("one.txt")); QVERIFY(!tree.contains("two.txt")); QVERIFY(tree.contains("renamed.txt"));
        QVERIFY(command(f.local, {"status", "--porcelain"}).contains("?? one.txt"));
    }
    void unbornCommitAndCommitHooksDoNotIncludeOtherFiles() {
        QTemporaryDir temp; command(temp.path(), {"init", "-q", "-b", "main"}); identity(temp.path());
        writeFile(temp.path() + "/chosen", "chosen"); writeFile(temp.path() + "/other", "other");
        command(temp.path(), {"add", "other"});
        const auto hook = temp.path() + "/.git/hooks/pre-commit";
        writeFile(hook, "#!/bin/sh\necho hook > hook-ran\ngit add .\n");
        QFile::setPermissions(hook, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        GitOperations api; api.setContext(temp.path()); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QVERIFY(api.info().value("unborn").toBool());
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.commit({rowId(api, "chosen")}, "Initial selected commit");
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(command(temp.path(), {"ls-tree", "--name-only", "HEAD"}).trimmed(), QByteArray("chosen"));
        QCOMPARE(command(temp.path(), {"show", ":other"}), QByteArray("other"));
        QVERIFY(!QFile::exists(temp.path() + "/hook-ran"));
    }
    void syncBehindFastForwardsAndAheadPushes() {
        Fixture f; f.remoteCommit("one.txt", "remote update\n");
        GitOperations api; api.setContext(f.local); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.synchronize();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(head(f.local), head(f.peer)); QCOMPARE(readFile(f.local + "/one.txt"), QByteArray("remote update\n"));
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("countsKnown").toBool(), 10000);
        QCOMPARE(api.info().value("ahead").toInt(), 0); QCOMPARE(api.info().value("behind").toInt(), 0);
        f.localCommit("two.txt", "local update\n");
        api.synchronize(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(head(f.remote), head(f.local));
    }
    void fetchUpdatesCountsWithoutTouchingWorktree() {
        Fixture f; GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QCOMPARE(api.info().value("behind").toInt(), 0);
        const auto before = head(f.local);
        f.remoteCommit("one.txt", "remote only\n");
        // No background network request claims knowledge of the new commit.
        api.refresh(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QCOMPARE(api.info().value("behind").toInt(), 0);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.fetch();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(result.last().at(1).toBool());
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("behind").toInt() == 1, 10000);
        QCOMPARE(api.info().value("ahead").toInt(), 0);
        QCOMPARE(head(f.local), before); QCOMPARE(readFile(f.local + "/one.txt"), QByteArray("one\n"));
    }
    void equalDoesNotCreateCommitsAndPullDoesNotPush() {
        Fixture f; GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        const auto before = head(f.local); QSignalSpy result(&api, &GitOperations::operationFinished);
        api.synchronize(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(result.last().at(1).toBool()); QCOMPARE(head(f.local), before); QCOMPARE(head(f.remote), before);
        f.localCommit("two.txt", "local only\n"); const auto remote = head(f.remote);
        api.pull(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000);
        QVERIFY(result.last().at(1).toBool()); QCOMPARE(head(f.remote), remote);
    }
    void divergentAndDirtyHistoriesAreNotMerged() {
        Fixture f; f.localCommit("one.txt", "local\n"); f.remoteCommit("two.txt", "remote\n");
        const auto before = head(f.local); GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.synchronize();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000); QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(f.local), before);
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("countsKnown").toBool(), 10000);
        QCOMPARE(api.info().value("ahead").toInt(), 1); QCOMPARE(api.info().value("behind").toInt(), 1);
        Fixture dirty; dirty.remoteCommit("two.txt", "remote\n"); writeFile(dirty.local + "/one.txt", "dirty\n");
        const auto dirtyBefore = head(dirty.local); api.setContext(dirty.local); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.synchronize(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000);
        QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(dirty.local), dirtyBefore);
        QCOMPARE(readFile(dirty.local + "/one.txt"), QByteArray("dirty\n"));
    }
    void missingUpstreamDetachedAndExplicitConfiguration() {
        Fixture f; command(f.local, {"branch", "--unset-upstream"});
        GitOperations api; api.setContext(f.local); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QVERIFY(api.info().value("upstream").toString().isEmpty()); QVERIFY(!api.info().value("countsKnown").toBool());
        QSignalSpy result(&api, &GitOperations::operationFinished); api.synchronize();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 10000); QVERIFY(!result.last().at(1).toBool());
        api.loadUpstreams(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000); QVERIFY(!api.upstreamTargets().isEmpty());
        api.setUpstream("refs/remotes/origin/main"); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 10000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(command(f.local, {"rev-parse", "--symbolic-full-name", "@{upstream}"}).trimmed(), QByteArray("refs/remotes/origin/main"));
        command(f.local, {"checkout", "--detach", "-q"}); api.refresh();
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("detached").toBool(), 10000);
        QCOMPARE(api.info().value("branch").toString(), head(f.local).left(8));
        api.synchronize(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 3, 10000); QVERIFY(!result.last().at(1).toBool());
    }
    void rejectedPushRefreshesCountsAndKeepsLocalCommit() {
        Fixture f; f.localCommit("one.txt", "left\n"); f.remoteCommit("two.txt", "right\n");
        const auto before = head(f.local); GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.push();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000); QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(f.local), before);
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("countsKnown").toBool(), 10000);
        QCOMPARE(api.info().value("ahead").toInt(), 1); QCOMPARE(api.info().value("behind").toInt(), 1);
    }
    void commitSuccessPushFailureAndIndexFailurePreserveCommit() {
        Fixture f;
        writeFile(f.remote + "/hooks/pre-receive", "#!/bin/sh\necho rejected-by-server >&2\nexit 1\n");
        QFile::setPermissions(f.remote + "/hooks/pre-receive", QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        const auto remote = head(f.remote); writeFile(f.local + "/one.txt", "new local\n");
        GitOperations api; api.setContext(f.local); QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.commit({rowId(api, "one.txt")}, "Local survives rejection", true);
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000); QVERIFY(!result.last().at(1).toBool()); QVERIFY(!api.lastCommit().isEmpty());
        QCOMPARE(head(f.local), api.lastCommit()); QCOMPARE(head(f.remote), remote);
        QVERIFY(result.last().at(2).toString().contains("rejected-by-server"));
        Fixture indexFailure; writeFile(indexFailure.local + "/one.txt", "commit despite index refresh failure\n");
        GitOperations failed(wrapper, nullptr); failed.setContext(indexFailure.local);
        QTRY_VERIFY_WITH_TIMEOUT(failed.available() && !failed.loading(), 10000);
        failed.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!failed.loading(), 10000);
        qputenv("LURVIKO_GIT_TEST_MODE", "fail-reset"); QSignalSpy partial(&failed, &GitOperations::operationFinished);
        failed.commit({rowId(failed, "one.txt")}, "Keep actual commit"); QTRY_COMPARE_WITH_TIMEOUT(partial.size(), 1, 15000);
        QVERIFY(!partial.last().at(1).toBool()); QVERIFY(!failed.lastCommit().isEmpty()); QCOMPARE(head(indexFailure.local), failed.lastCommit());
    }
    void authenticationErrorsAreRedactedAndBranchChangesStopSync() {
        Fixture f; GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        qputenv("LURVIKO_GIT_TEST_MODE", "auth"); QSignalSpy result(&api, &GitOperations::operationFinished); api.fetch();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 10000); QVERIFY(!result.last().at(1).toBool());
        QVERIFY(!result.last().at(2).toString().contains("secret-token")); QVERIFY(result.last().at(2).toString().contains("Authentication failed"));
        command(f.local, {"branch", "other"}); f.remoteCommit("one.txt", "remote\n"); const auto before = head(f.local);
        qputenv("LURVIKO_GIT_TEST_MODE", "switch"); api.synchronize();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000); QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(f.local), before);
        QCOMPARE(command(f.local, {"branch", "--show-current"}).trimmed(), QByteArray("other"));
    }
    void worktreesShareWriterLockAndCancellationKeepsUiResponsive() {
        Fixture f; const auto worktree = f.temp.path() + "/worktree";
        command(f.local, {"worktree", "add", "-q", "-b", "feature", worktree}); command(worktree, {"branch", "--set-upstream-to=origin/main"});
        GitOperations first(wrapper, nullptr), second(wrapper, nullptr);
        first.setContext(f.local); second.setContext(worktree);
        QTRY_VERIFY_WITH_TIMEOUT(first.available() && second.available() && !first.loading() && !second.loading(), 10000);
        qputenv("LURVIKO_GIT_TEST_MODE", "slow-fetch");
        QSignalSpy one(&first, &GitOperations::operationFinished), two(&second, &GitOperations::operationFinished);
        int beats = 0; QTimer timer; timer.setInterval(5); connect(&timer, &QTimer::timeout, [&] { ++beats; }); timer.start();
        first.fetch(); QTest::qWait(200); second.fetch();
        QTRY_COMPARE_WITH_TIMEOUT(two.size(), 1, 10000); QVERIFY(!two.last().at(1).toBool());
        first.cancel(); QTRY_COMPARE_WITH_TIMEOUT(one.size(), 1, 10000); QVERIFY(!one.last().at(1).toBool()); QVERIFY(beats > 10);
        qunsetenv("LURVIKO_GIT_TEST_MODE"); second.fetch(); QTRY_COMPARE_WITH_TIMEOUT(two.size(), 2, 10000);
        QVERIFY2(two.last().at(1).toBool(), qPrintable(two.last().at(2).toString()));
    }
    void nestedRepositoriesHistoryDiffAndSafeWebUrls() {
        Fixture f; const auto nested = f.local + "/nested";
        QDir().mkpath(nested); command(nested, {"init", "-q", "-b", "inside"}); identity(nested);
        writeFile(nested + "/file", "nested\n"); command(nested, {"add", "."}); command(nested, {"commit", "-qm", "Nested commit"});
        GitOperations api; api.setContext(nested + "/file", false);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000); QCOMPARE(api.info().value("root").toString(), nested);
        api.loadHistory(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000); QCOMPARE(api.history().size(), 1);
        writeFile(nested + "/file", "changed\n"); api.loadDiff(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000); QVERIFY(api.detailText().contains("changed"));
        api.setContext(f.temp.path()); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000); QVERIFY(!api.available());
        QCOMPARE(GitOperations::remoteWebUrl("git@gitlab.example:group/repo.git").toString(), QString("https://gitlab.example/group/repo"));
        QCOMPARE(GitOperations::remoteWebUrl("https://secret@gitea.example:3000/u/r.git?token=secret").toString(), QString("https://gitea.example:3000/u/r"));
        QVERIFY(GitOperations::remoteWebUrl("file:///tmp/repo.git").isEmpty());
        QVERIFY(GitOperations::remoteWebUrl("ext::sh arbitrary").isEmpty());
        QCOMPARE(GitOperations::remoteWebUrl("git@[2001:db8::1]:team/repo.git").toString(), QString("https://[2001:db8::1]/team/repo"));
    }
    void exportPatchCoversAllChangesWithoutTouchingIndex() {
        Fixture f;
        writeFile(f.local + "/one.txt", "one\nunstaged\n");
        writeFile(f.local + "/staged.txt", "staged\n"); command(f.local, {"add", "staged.txt"});
        writeFile(f.local + "/untracked ı.txt", "untracked\n");
        writeFile(f.local + "/binary.bin", QByteArray("\0\1\2", 3));
        QVERIFY(QFile::remove(f.local + "/two.txt"));
        const auto indexBefore = command(f.local, {"ls-files", "-s"});
        const auto statusBefore = command(f.local, {"status", "--porcelain"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        const auto target = f.temp.path() + "/out/changes.patch"; QDir().mkpath(f.temp.path() + "/out");
        QSignalSpy result(&api, &GitOperations::operationFinished);
        api.exportPatch(QUrl::fromLocalFile(target));
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(result.last().at(0).toString(), QString("export-patch"));
        QCOMPARE(command(f.local, {"ls-files", "-s"}), indexBefore);
        QCOMPARE(command(f.local, {"status", "--porcelain"}), statusBefore);
        const auto patch = readFile(target);
        QVERIFY(patch.contains("+unstaged")); QVERIFY(patch.contains("+staged")); QVERIFY(patch.contains("+untracked"));
        QVERIFY(patch.contains("deleted file mode")); QVERIFY(patch.contains("GIT binary patch"));
        // The patch reproduces the working copy on a clean clone.
        const auto clean = f.temp.path() + "/clean";
        command(f.temp.path(), {"clone", "-q", f.remote, clean});
        command(clean, {"apply", "--index", target});
        QCOMPARE(readFile(clean + "/one.txt"), QByteArray("one\nunstaged\n"));
        QCOMPARE(readFile(clean + "/untracked ı.txt"), QByteArray("untracked\n"));
        QCOMPARE(readFile(clean + "/binary.bin"), QByteArray("\0\1\2", 3));
        QVERIFY(!QFile::exists(clean + "/two.txt"));
        // A clean tree reports an error instead of writing an empty file.
        GitOperations peer; peer.setContext(f.peer);
        QTRY_VERIFY_WITH_TIMEOUT(peer.available() && !peer.loading(), 10000);
        QSignalSpy empty(&peer, &GitOperations::operationFinished);
        const auto none = f.temp.path() + "/out/none.patch";
        peer.exportPatch(QUrl::fromLocalFile(none));
        QTRY_COMPARE_WITH_TIMEOUT(empty.size(), 1, 15000);
        QVERIFY(!empty.last().at(1).toBool()); QVERIFY(!QFile::exists(none));
    }
    void externalPatchIsCheckedThenAppliedAtomically() {
        Fixture f;
        writeFile(f.local + "/one.txt", "one\npatched\n");
        writeFile(f.local + "/added ı.txt", "added\n");
        QVERIFY(QFile::remove(f.local + "/two.txt"));
        const auto patch = f.temp.path() + "/external.patch";
        {
            GitOperations source; source.setContext(f.local);
            QTRY_VERIFY_WITH_TIMEOUT(source.available() && !source.loading(), 10000);
            QSignalSpy exported(&source, &GitOperations::operationFinished);
            source.exportPatch(QUrl::fromLocalFile(patch));
            QTRY_COMPARE_WITH_TIMEOUT(exported.size(), 1, 15000);
            QVERIFY2(exported.last().at(1).toBool(), qPrintable(exported.last().at(2).toString()));
        }
        GitOperations api; api.setContext(f.peer);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished);

        // Not a patch: rejected with nothing changed.
        const auto bogus = f.temp.path() + "/bogus.patch"; writeFile(bogus, "hello\n");
        api.checkPatch(QUrl::fromLocalFile(bogus));
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(!result.last().at(1).toBool());

        api.checkPatch(QUrl::fromLocalFile(patch));
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(result.last().at(0).toString(), QString("check-patch"));
        QVERIFY(api.patchPreview().contains("one.txt"));
        QCOMPARE(readFile(f.peer + "/one.txt"), QByteArray("one\n"));
        QVERIFY(command(f.peer, {"status", "--porcelain"}).isEmpty());

        api.applyPatch(QUrl::fromLocalFile(patch), true);
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 3, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(readFile(f.peer + "/one.txt"), QByteArray("one\npatched\n"));
        QCOMPARE(readFile(f.peer + "/added ı.txt"), QByteArray("added\n"));
        QVERIFY(!QFile::exists(f.peer + "/two.txt"));
        QCOMPARE(command(f.peer, {"show", ":one.txt"}), QByteArray("one\npatched\n"));

        // Re-checking the same patch names the situation instead of listing
        // every file, and keeps Git's full report in the preview.
        api.checkPatch(QUrl::fromLocalFile(patch));
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 4, 15000);
        QVERIFY(!result.last().at(1).toBool());
        const auto already = result.last().at(2).toString();
        QVERIFY2(already.contains("already applied") || already.contains("zaten uygulanmış"), qPrintable(already));
        QVERIFY(!already.contains('\n'));
        QVERIFY(api.patchPreview().contains("one.txt"));

        // Applying twice fails during the check and leaves the tree as it is.
        writeFile(f.peer + "/one.txt", "local edit\n");
        api.applyPatch(QUrl::fromLocalFile(patch));
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 5, 15000);
        QVERIFY(!result.last().at(1).toBool());
        QCOMPARE(readFile(f.peer + "/one.txt"), QByteArray("local edit\n"));
        QCOMPARE(readFile(f.peer + "/added ı.txt"), QByteArray("added\n"));
    }
    void signingFailureDoesNotAdvanceHeadAndPathsStayLiteral() {
        Fixture f;
        const auto before = head(f.local);
        writeFile(f.local + "/:(glob)*", "literal path\n");
        writeFile(f.local + "/other-new", "must remain untracked\n");
        command(f.local, {"config", "commit.gpgsign", "invalid-boolean"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        const auto selected = rowId(api, ":(glob)*"); QVERIFY(!selected.isEmpty());
        QSignalSpy result(&api, &GitOperations::operationFinished);
        api.commit({selected}, "Do not silently skip signing");
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(f.local), before);
        command(f.local, {"config", "commit.gpgsign", "false"});
        api.commit({selected}, "Literal path");
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 2, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
        QCOMPARE(command(f.local, {"show", "HEAD::(glob)*"}), QByteArray("literal path\n"));
        QVERIFY(command(f.local, {"status", "--porcelain"}).contains("?? other-new"));
    }
    void idleAndNonRepositoryContextsDoNotPollGit() {
        Fixture f; const auto trace = helpers.path() + "/idle-trace";
        QFile::remove(trace); qputenv("LURVIKO_GIT_TEST_LOG", trace.toUtf8());
        GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QTest::qWait(700); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        const auto settled = readFile(trace); QVERIFY(!settled.isEmpty());
        QTest::qWait(1100); QCOMPARE(readFile(trace), settled);
        QVERIFY(!settled.contains("\"fetch\""));
        api.setContext(f.temp.path()); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QVERIFY(!api.available()); const auto outside = readFile(trace);
        QTest::qWait(400); QCOMPARE(readFile(trace), outside);
    }
    void largeChangeListsStayBoundedAndDoNotBlockTheUi() {
        Fixture f;
        for (int i = 0; i < 10020; ++i) writeFile(f.local + "/new-" + QString::number(i), "x");
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 15000);
        int beats = 0; QTimer timer; timer.setInterval(1); connect(&timer, &QTimer::timeout, [&] { ++beats; }); timer.start();
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 15000);
        QCOMPARE(api.changes().size(), 10000); QVERIFY(api.info().value("changesTruncated").toBool());
        QVERIFY(beats > 0);
        api.refresh(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 15000);
        QVERIFY(api.info().value("changesTruncated").toBool());
    }
    void destroyingAnOperatingPaneReleasesItsWriterLock() {
        Fixture f; qputenv("LURVIKO_GIT_TEST_MODE", "slow-fetch");
        auto* api = new GitOperations(wrapper, nullptr); api->setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api->available() && !api->loading(), 10000);
        api->fetch(); QTest::qWait(100); delete api;
        QTest::qWait(1100);
        qunsetenv("LURVIKO_GIT_TEST_MODE");
        GitOperations next; next.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(next.available() && !next.loading(), 10000);
        QSignalSpy result(&next, &GitOperations::operationFinished); next.fetch();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY2(result.last().at(1).toBool(), qPrintable(result.last().at(2).toString()));
    }
    void cancellationStopsCredentialChildProcesses() {
        Fixture f; const auto marker = helpers.path() + "/child-pid";
        QFile::remove(marker); qputenv("LURVIKO_GIT_TEST_CHILD", marker.toUtf8());
        qputenv("LURVIKO_GIT_TEST_MODE", "child");
        GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.fetch();
        QTRY_VERIFY_WITH_TIMEOUT(!readFile(marker).isEmpty(), 10000);
        const auto child = readFile(marker).toLongLong(); QVERIFY(child > 1);
        api.cancel(); QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 5000);
        QVERIFY(!result.last().at(1).toBool());
        QTRY_VERIFY_WITH_TIMEOUT(::kill(child, 0) < 0 || readFile("/proc/" + QString::number(child) + "/stat").contains(") Z "), 5000);
    }
    void oversizedDetailsFailWithAVisibleLimitError() {
        Fixture f; GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        qputenv("LURVIKO_GIT_TEST_MODE", "oversized");
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QVERIFY(api.error().contains("limit") || api.error().contains(QString::fromUtf8("sınır")));
        QVERIFY(api.available()); QVERIFY(api.changes().isEmpty());
    }
    void changedRemoteAddressStopsSyncBeforePush_data() {
        QTest::addColumn<QByteArray>("mode");
        QTest::newRow("fetch-url") << QByteArray("redirect");
        QTest::newRow("push-url") << QByteArray("redirect-push");
    }
    void changedRemoteAddressStopsSyncBeforePush() {
        QFETCH(QByteArray, mode);
        Fixture f;
        const auto other = f.temp.path() + "/other.git";
        command(f.temp.path(), {"clone", "-q", "--bare", f.remote, other});
        const auto before = head(other); f.localCommit("one.txt", "keep local\n");
        GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        qputenv("LURVIKO_GIT_TEST_MODE", mode); qputenv("LURVIKO_GIT_TEST_REDIRECT", other.toUtf8());
        QSignalSpy result(&api, &GitOperations::operationFinished); api.synchronize();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(!result.last().at(1).toBool()); QCOMPARE(head(other), before); QCOMPARE(head(f.remote), before);
    }
    void unsupportedPushUrlDoesNotStartPush() {
        Fixture f; f.localCommit("one.txt", "local\n");
        command(f.local, {"remote", "set-url", "--push", "origin", "custom-helper::payload"});
        const auto trace = helpers.path() + "/push-trace";
        QFile::remove(trace); qputenv("LURVIKO_GIT_TEST_LOG", trace.toUtf8());
        GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy result(&api, &GitOperations::operationFinished); api.push();
        QTRY_COMPARE_WITH_TIMEOUT(result.size(), 1, 15000);
        QVERIFY(!result.last().at(1).toBool());
        const auto lines = readFile(trace).split('\n');
        for (const auto& line : lines) {
            const auto args = QJsonDocument::fromJson(line).array();
            QVERIFY(!args.contains("push"));
        }
    }
    void tagSuggestionsAreNumericAndRemoteAware() {
        Fixture f;
        command(f.local, {"tag", "v1.5.9"});
        command(f.local, {"tag", "v1.5.10"});
        command(f.local, {"tag", "release-test"});
        command(f.local, {"tag", "v2.3.3-rc.1"});
        command(f.peer, {"tag", "v2.3.4"});
        command(f.peer, {"push", "-q", "origin", "refs/tags/v2.3.4"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadTags(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 20000);
        const auto info = api.tagInfo();
        QCOMPARE(info.value("latest").toString(), QString("v2.3.4"));
        QCOMPARE(info.value("patch").toString(), QString("v2.3.5"));
        QCOMPARE(info.value("minor").toString(), QString("v2.4.0"));
        QCOMPARE(info.value("major").toString(), QString("v3.0.0"));
        QVERIFY(info.value("remoteVerified").toBool());
        bool local = false, remote = false;
        for (const auto& item : api.tags()) {
            const auto row = item.toMap();
            if (row.value("name") == "v1.5.10") local = row.value("local").toBool();
            if (row.value("name") == "v2.3.4") remote = row.value("remote").toBool();
        }
        QVERIFY(local); QVERIFY(remote);
    }
    void patchDoesNotRollOverAtNine() {
        Fixture f;
        command(f.local, {"tag", "v1.5.9"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadTags(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 20000);
        QCOMPARE(api.tagInfo().value("patch").toString(), QString("v1.5.10"));
        QCOMPARE(api.tagInfo().value("minor").toString(), QString("v1.6.0"));
    }
    void standaloneTagCreatesAnnotatedAndPublishesWithoutNewCommit() {
        Fixture f; const auto before = head(f.local);
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.createTag("v1.6.0", true);
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        QCOMPARE(head(f.local), before);
        QCOMPARE(QString::fromUtf8(command(f.local, {"cat-file", "-t", "refs/tags/v1.6.0"})).trimmed(), QString("tag"));
        QCOMPARE(command(f.remote, {"rev-parse", "refs/tags/v1.6.0"}), command(f.local, {"rev-parse", "refs/tags/v1.6.0"}));
        done.clear(); api.pushTag("v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(done.last().at(1).toBool());
        QCOMPARE(head(f.local), before);
    }
    void conflictingTagNeverOverwritesLocalOrRemote() {
        Fixture f; command(f.local, {"tag", "v1.6.0"});
        const auto localObject = command(f.local, {"rev-parse", "refs/tags/v1.6.0"});
        command(f.peer, {"tag", "v1.7.0"});
        command(f.peer, {"push", "-q", "origin", "refs/tags/v1.7.0"});
        const auto remoteObject = command(f.remote, {"rev-parse", "refs/tags/v1.7.0"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.createTag("v1.6.0", true);
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(!done.last().at(1).toBool());
        QCOMPARE(command(f.local, {"rev-parse", "refs/tags/v1.6.0"}), localObject);
        done.clear(); api.createTag("v1.7.0", true);
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(!done.last().at(1).toBool());
        QCOMPARE(command(f.remote, {"rev-parse", "refs/tags/v1.7.0"}), remoteObject);
        QVERIFY(command(f.local, {"tag", "-l", "v1.7.0"}).trimmed().isEmpty());
    }
    void commitPushTagPreservesUnselectedStagedFiles() {
        Fixture f;
        writeFile(f.local + "/one.txt", "selected changed\n");
        writeFile(f.local + "/two.txt", "staged not chosen\n"); command(f.local, {"add", "two.txt"});
        const auto stage = command(f.local, {"show", ":two.txt"});
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        const auto chosen = rowId(api, "one.txt"); QVERIFY(!chosen.isEmpty());
        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.commit({chosen}, "feat: selected commit with tag", true, "v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        QCOMPARE(head(f.local), head(f.remote));
        QCOMPARE(command(f.local, {"show", ":two.txt"}), stage);
        QCOMPARE(command(f.local, {"show", "HEAD:two.txt"}), QByteArray("two\n"));
        QCOMPARE(QString::fromUtf8(command(f.local, {"cat-file", "-t", "refs/tags/v1.6.0"})).trimmed(), QString("tag"));
        QCOMPARE(command(f.remote, {"rev-parse", "refs/tags/v1.6.0"}), command(f.local, {"rev-parse", "refs/tags/v1.6.0"}));
        QCOMPARE(api.operationSteps().size(), 4); // Commit, local tag, branch, remote tag.
    }
    void branchPushFailurePreservesCommitAndTagForManualRetry() {
        Fixture f;
        writeFile(f.local + "/one.txt", "chosen\n");
        command(f.local, {"remote", "set-url", "--push", "origin", f.temp.path() + "/nonexistent.git"});
        const auto before = head(f.remote);
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.commit({rowId(api, "one.txt")}, "feat: local changes survive failure", true, "v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(!done.last().at(1).toBool());
        QCOMPARE(head(f.remote), before);
        QVERIFY(!api.lastCommit().isEmpty());
        QVERIFY(!command(f.local, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
        command(f.local, {"remote", "set-url", "--push", "origin", f.remote});
        done.clear(); api.push();
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        done.clear(); api.pushTag("v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        QCOMPARE(head(f.remote), head(f.local));
        QVERIFY(!command(f.remote, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
    }
    void tagPushFailureCanRetryWithoutDuplicateCommit() {
        Fixture f; writeFile(f.local + "/one.txt", "chosen\n");
        GitOperations api(wrapper, nullptr); api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QSignalSpy done(&api, &GitOperations::operationFinished);
        qputenv("LURVIKO_GIT_TEST_MODE", "reject-tag");
        api.commit({rowId(api, "one.txt")}, "feat: tag retry", true, "v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(!done.last().at(1).toBool());
        const auto committed = head(f.local);
        QCOMPARE(head(f.remote), committed); // Branch push must not be undone.
        QVERIFY(command(f.remote, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
        QVERIFY(!command(f.local, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
        QVERIFY(api.operationSteps().size() >= 5);
        qunsetenv("LURVIKO_GIT_TEST_MODE");
        done.clear(); api.pushTag("v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        QCOMPARE(head(f.local), committed);
        QCOMPARE(head(f.remote), committed);
        QVERIFY(!command(f.remote, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
    }
    void unavailableRemotePreventsCommitWhenTagRequested() {
        Fixture f; writeFile(f.local + "/one.txt", "will remain uncommitted\n");
        command(f.local, {"remote", "set-url", "origin", f.temp.path() + "/offline.git"});
        const auto before = head(f.local);
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        api.loadChanges(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading(), 10000);
        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.commit({rowId(api, "one.txt")}, "feat: should not write", true, "v1.6.0");
        QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 20000);
        QVERIFY(!done.last().at(1).toBool());
        QCOMPARE(head(f.local), before);
        QVERIFY(command(f.local, {"tag", "-l", "v1.6.0"}).trimmed().isEmpty());
    }
    void outgoingReviewListsFilesAndUndoKeepsChanges() {
        Fixture f; const auto initial = head(f.local);
        writeFile(f.local + "/one.txt", "modified\n"); writeFile(f.local + "/three.txt", "new\n");
        command(f.local, {"rm", "-q", "two.txt"}); command(f.local, {"add", "."}); command(f.local, {"commit", "-qm", "feat: review me\n\nBody line"});
        writeFile(f.local + "/one.txt", "second\n"); command(f.local, {"commit", "-qam", "fix: second"});
        const auto tip = head(f.local), remote = head(f.remote);
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QCOMPARE(api.info().value("unpushed").toInt(), 2); QVERIFY(api.info().value("unpushedKnown").toBool());
        api.loadOutgoing(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && !api.outgoing().isEmpty(), 10000);
        const auto commits = api.outgoing().value("commits").toList();
        QCOMPARE(commits.size(), 2); QVERIFY(api.outgoing().value("available").toBool());
        QCOMPARE(api.outgoing().value("head").toString(), tip); QCOMPARE(api.outgoing().value("base").toString(), QString("origin/main"));
        QCOMPARE(commits.at(0).toMap().value("subject").toString(), QString("fix: second"));
        const auto first = commits.at(1).toMap();
        QCOMPARE(first.value("message").toString(), QString("feat: review me\n\nBody line"));
        QMap<QString, QString> statuses;
        for (const auto& file : first.value("files").toList()) statuses.insert(file.toMap().value("path").toString(), file.toMap().value("status").toString());
        QCOMPARE(statuses.value("one.txt"), QString("modified")); QCOMPARE(statuses.value("two.txt"), QString("deleted")); QCOMPARE(statuses.value("three.txt"), QString("added"));

        QSignalSpy done(&api, &GitOperations::operationFinished);
        api.push(QString(40, '0')); QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 15000);
        QVERIFY(!done.last().at(1).toBool()); QCOMPARE(head(f.remote), remote);
        done.clear(); api.undoCommits(first.value("hash").toString(), QString(40, '0')); QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 15000);
        QVERIFY(!done.last().at(1).toBool()); QCOMPARE(head(f.local), tip);
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && !api.busy(), 10000);
        done.clear(); api.undoCommits(initial, tip); QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 15000);
        QVERIFY(!done.last().at(1).toBool()); QCOMPARE(head(f.local), tip); // Pushed history is never undone.
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && !api.busy(), 10000);

        done.clear(); api.undoCommits(first.value("hash").toString(), tip); QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 15000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString()));
        QCOMPARE(head(f.local), initial); QCOMPARE(head(f.remote), remote);
        QCOMPARE(readFile(f.local + "/one.txt"), QByteArray("second\n")); QVERIFY(!QFile::exists(f.local + "/two.txt"));
        const auto staged = QString::fromUtf8(command(f.local, {"diff", "--cached", "--name-status"}));
        QVERIFY(staged.contains("M\tone.txt")); QVERIFY(staged.contains("D\ttwo.txt")); QVERIFY(staged.contains("A\tthree.txt"));
        QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("unpushed").toInt() == 0, 10000);

        command(f.local, {"commit", "-qm", "feat: recommitted"}); const auto again = head(f.local);
        api.refresh(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && api.info().value("unpushed").toInt() == 1, 10000);
        done.clear(); api.push(again); QTRY_COMPARE_WITH_TIMEOUT(done.size(), 1, 15000);
        QVERIFY2(done.last().at(1).toBool(), qPrintable(done.last().at(2).toString())); QCOMPARE(head(f.remote), again);
    }
    void branchWithoutUpstreamComparesWithAllRemotes() {
        Fixture f; command(f.local, {"switch", "-qc", "feature"}); f.localCommit("one.txt", "feature\n");
        GitOperations api; api.setContext(f.local);
        QTRY_VERIFY_WITH_TIMEOUT(api.available() && !api.loading(), 10000);
        QVERIFY(api.info().value("upstream").toString().isEmpty());
        QCOMPARE(api.info().value("unpushed").toInt(), 1);
        api.loadOutgoing(); QTRY_VERIFY_WITH_TIMEOUT(!api.loading() && !api.outgoing().isEmpty(), 10000);
        QCOMPARE(api.outgoing().value("commits").toList().size(), 1); QCOMPARE(api.outgoing().value("base").toString(), QString("remotes"));
        Fixture lonely; command(lonely.local, {"remote", "remove", "origin"});
        GitOperations local; local.setContext(lonely.local);
        QTRY_VERIFY_WITH_TIMEOUT(local.available() && !local.loading(), 10000);
        QVERIFY(!local.info().value("unpushedKnown").toBool());
    }

};
QTEST_GUILESS_MAIN(GitOperationsTests)
#include "git_operations_tests.moc"
