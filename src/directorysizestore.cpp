#include "filemetadata_p.h"
#include "directorysizestore_p.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>
#include <QStorageInfo>
#include <QThread>
#include <QUuid>
#include <dirent.h>
#include <fcntl.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <time.h>
#include <unistd.h>
#include <cerrno>
#include <algorithm>
#include <cstring>
#include <set>
#include <map>
#include <stdexcept>
#include <vector>

QSet<QString> directorySizeMountBoundaries()
{
    QSet<QString> paths { "/proc", "/sys", "/dev", "/run" };
    // Qt filters some virtual filesystems out of mountedVolumes(). Linux's
    // mount table also covers bind mounts and must define our traversal limits.
    QFile mounts(QStringLiteral("/proc/self/mountinfo"));
    if (mounts.open(QIODevice::ReadOnly)) {
        const auto lines = mounts.read(1024 * 1024).split('\n');
        for (const auto& line : lines) {
            const auto fields = line.split(' ');
            if (fields.size() < 6)
                continue;
            auto path = fields.at(4);
            path.replace("\\040", " ").replace("\\011", "\t").replace("\\012", "\n").replace("\\134", "\\");
            if (path != "/")
                paths.insert(QDir::cleanPath(QFile::decodeName(path)));
        }
    } else {
        for (const auto& volume : QStorageInfo::mountedVolumes())
            if (volume.rootPath() != "/")
                paths.insert(QDir::cleanPath(volume.rootPath()));
    }
    return paths;
}

namespace {
constexpr auto columns
    = "id,parent,name,kind,bytes,files,folders,unknowns,known,device,inode,mtime,ctime,verified,scope,own,links";
struct Totals {
    qint64 bytes = 0, files = 0, folders = 0, unknowns = 0;
    // Names below this entry that belong to a file with more than one name.
    qint64 links = 0;
    Totals operator-(const Totals& v) const
    {
        return { bytes - v.bytes, files - v.files, folders - v.folders, unknowns - v.unknowns, links - v.links };
    }
};
struct Node {
    qint64 id = 0, parent = 0;
    QString name;
    int kind = 0;
    Totals totals;
    bool known = false;
    QString device, inode;
    qint64 modified = 0, changed = 0;
    QString verified;
    int scope = 0; // 1: independent mounted volume; 2: excluded virtual filesystem.
    qint64 own = 0; // A directory's own blocks; part of its bytes.
    Totals contribution(bool toParent = true) const
    {
        if (toParent && scope)
            return { };
        auto v = totals;
        if (kind == 1)
            ++v.folders;
        return v;
    }
};
qint64 stamp(const timespec& v) { return qint64(v.tv_sec) * 1000000000 + v.tv_nsec; }
qint64 blocks(const struct stat& v) { return qint64(v.st_blocks) * 512; }
qint64 wallTime()
{
    timespec v { };
    ::clock_gettime(CLOCK_MONOTONIC, &v);
    return stamp(v);
}
QString device(const struct stat& v) { return QString::number(qulonglong(v.st_dev)); }
QString inode(const struct stat& v) { return QString::number(qulonglong(v.st_ino)); }
bool within(const QString& path, const QString& root)
{
    return path == root || path.startsWith(root == "/" ? root : root + '/');
}

class Store {
public:
    explicit Store(const DirectorySizeWork& input)
        : work(input)
        , connection(QUuid::createUuid().toString(QUuid::Id128))
    {
    }
    void initialize(bool readOnly = false)
    {
        ownDirectory = QFileInfo(work.databasePath).absolutePath();
        if (!readOnly && !QDir().mkpath(ownDirectory))
            throw std::runtime_error("Cannot create directory-size cache");
        db = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"), connection);
        db.setDatabaseName(work.databasePath);
        db.setConnectOptions(readOnly ? QStringLiteral("QSQLITE_OPEN_READONLY;QSQLITE_BUSY_TIMEOUT=150")
                                    : QStringLiteral("QSQLITE_BUSY_TIMEOUT=3000"));
        if (!db.open())
            fail(db.lastError().text());
        sql(readOnly ? "PRAGMA cache_size=-2048" : "PRAGMA cache_size=-8192");
        if (readOnly) {
            byId = prepared(QString("SELECT %1 FROM entries WHERE id=?").arg(columns));
            byName = prepared(QString("SELECT %1 FROM entries WHERE parent=? AND name=?").arg(columns));
            auto policy = sql("SELECT value FROM cache_info WHERE key='scope-accounting'");
            if (!policy.next() || policy.value(0).toInt() < 2)
                fail("Directory-size cache upgrade is in progress.");
            mountBoundaries = directorySizeMountBoundaries();
            this->readOnly = true;
            return;
        }
        QFile::setPermissions(work.databasePath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        for (const auto& file : work.obsoleteFiles)
            QFile::remove(file);
        // Independent readers must be able to restore cached child totals
        // while the serial writer is verifying a large parent tree.
        sql("PRAGMA journal_mode=WAL");
        // A long warmup rewrites the same totals many times; without a limit
        // the WAL file keeps its peak size (tens of MB for a ~1 MB index).
        sql("PRAGMA journal_size_limit=4194304");
        mountBoundaries = directorySizeMountBoundaries();
        virtualRoots = { "/proc", "/sys", "/dev", "/run" };
        for (const auto& path : work.virtualRoots)
            virtualRoots.insert(QDir::cleanPath(path));
        for (const auto& path : work.mountBoundaries)
            mountBoundaries.insert(QDir::cleanPath(path));
        sql("PRAGMA temp_store=FILE");
        sql("PRAGMA synchronous=NORMAL");
        sql("CREATE TABLE IF NOT EXISTS entries(id INTEGER PRIMARY KEY,parent INTEGER,name TEXT NOT "
            "NULL,kind INTEGER NOT NULL,"
            "bytes INTEGER NOT NULL DEFAULT 0,files INTEGER NOT NULL DEFAULT 0,folders INTEGER NOT NULL "
            "DEFAULT 0,"
            "unknowns INTEGER NOT NULL DEFAULT 0,known INTEGER NOT NULL DEFAULT 0,device TEXT,inode TEXT,"
            "mtime INTEGER,ctime INTEGER,seen TEXT,verified TEXT,scope INTEGER NOT NULL DEFAULT 0,"
            "own INTEGER NOT NULL DEFAULT 0,links INTEGER NOT NULL DEFAULT 0,UNIQUE(parent,name))");
        ensureColumn("entries", "scope", "INTEGER NOT NULL DEFAULT 0");
        sql("CREATE INDEX IF NOT EXISTS entry_parent ON entries(parent)");
        // "links" lets a new name find the other names of its file that were
        // recorded while the file still had one, without reading every name
        // of a file that has thousands.
        sql("CREATE INDEX IF NOT EXISTS entry_identity ON entries(device,inode,links) WHERE kind=2");
        sql("CREATE INDEX IF NOT EXISTS directory_parent ON entries(parent,id) WHERE kind=1");
        // Everything shared() reads, for the few names that belong to a file
        // with several: it never touches the table itself.
        sql("CREATE INDEX IF NOT EXISTS link_parent ON entries(parent,device,inode,bytes,scope) "
            "WHERE kind=2 AND links>0");
        sql("CREATE TABLE IF NOT EXISTS roots(path TEXT PRIMARY KEY,node INTEGER,mount TEXT,watch_session TEXT,"
            "needs_verify INTEGER NOT NULL DEFAULT 0,shared INTEGER NOT NULL DEFAULT 0,shared_key TEXT)");
        ensureColumn("roots", "watch_session", "TEXT");
        ensureColumn("roots", "needs_verify", "INTEGER NOT NULL DEFAULT 0");
        sql("CREATE TABLE IF NOT EXISTS cache_info(key TEXT PRIMARY KEY,value TEXT)");
        sql("CREATE TABLE IF NOT EXISTS dirty_paths(path TEXT PRIMARY KEY)");
        // shared() keeps its answer for a tree until a name of a file with
        // several names is added, removed or changed anywhere, or a folder
        // holding such names moves. Removals and changes are counted by the
        // database itself, so no way of writing a record can leave a kept
        // answer stale; plain files (nearly all) and folder totals do not
        // count. New names are counted by countLinkedName(): a trigger on
        // INSERT would run for every one of millions of plain files.
        sql("INSERT OR IGNORE INTO cache_info(key,value) VALUES('linked-names','0')");
        const QString counted = QStringLiteral(" BEGIN UPDATE cache_info SET value=value+1 WHERE key='linked-names'; END");
        sql("CREATE TRIGGER IF NOT EXISTS linked_name_removed AFTER DELETE ON entries WHEN OLD.links>0" + counted);
        sql("CREATE TRIGGER IF NOT EXISTS linked_name_changed AFTER UPDATE OF parent,kind,bytes,device,inode,scope,links "
            "ON entries WHEN (OLD.kind=2 OR NEW.kind=2) AND (OLD.links>0 OR NEW.links>0) AND (OLD.bytes<>NEW.bytes "
            "OR OLD.links<>NEW.links OR OLD.kind<>NEW.kind OR OLD.scope<>NEW.scope OR OLD.parent IS NOT NEW.parent "
            "OR OLD.device IS NOT NEW.device OR OLD.inode IS NOT NEW.inode)" + counted);
        sql("CREATE TRIGGER IF NOT EXISTS linked_folder_moved AFTER UPDATE OF parent,scope ON entries "
            "WHEN OLD.kind=1 AND OLD.links>0 AND (OLD.scope<>NEW.scope OR OLD.parent IS NOT NEW.parent)" + counted);
        sql("INSERT OR IGNORE INTO entries(id,parent,name,kind,unknowns) VALUES(1,NULL,'',1,1)");
        if (!db.transaction())
            fail(db.lastError().text());
        byId = prepared(QString("SELECT %1 FROM entries WHERE id=?").arg(columns));
        byName = prepared(QString("SELECT %1 FROM entries WHERE parent=? AND name=?").arg(columns));
        insert = prepared(
            "INSERT INTO entries(parent,name,kind,bytes,files,unknowns,known,device,inode,mtime,ctime,seen,scope,own,links) "
            "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)");
        update = prepared("UPDATE entries SET device=?,inode=?,mtime=?,ctime=?,seen=?,scope=? WHERE id=?");
        childTotals = prepared(
            "SELECT COALESCE(SUM(CASE WHEN scope=0 THEN bytes ELSE 0 END),0),"
            "COALESCE(SUM(CASE WHEN scope=0 THEN files ELSE 0 END),0),"
            "COALESCE(SUM(CASE WHEN scope=0 THEN folders+CASE WHEN kind=1 THEN 1 ELSE 0 END ELSE 0 END),0),"
            "COALESCE(SUM(CASE WHEN scope=0 THEN unknowns ELSE 0 END),0),"
            "COALESCE(SUM(CASE WHEN scope=0 THEN links ELSE 0 END),0) FROM entries WHERE parent=?");
        // A directory occupies blocks of its own on top of what it contains.
        saveTotals = prepared(
            "UPDATE entries SET bytes=?+own,files=?,folders=?,unknowns=?,links=?,known=?,verified=? WHERE id=?");
        unflaggedNames = prepared("SELECT id,parent,scope FROM entries WHERE kind=2 AND device=? AND inode=? AND links=0");
        anyChild = prepared("SELECT 1 FROM entries WHERE parent=? LIMIT 1");
        childBatch = prepared(
            QString("SELECT %1 FROM entries WHERE parent=? AND id>? ORDER BY id LIMIT 64").arg(columns));
        // Subdirectories of up to 64 directories per statement, served by the
        // partial index directory_parent(parent,id) WHERE kind=1: a directory
        // holding 100,000 files costs no more than an empty one.
        directoryBatch = prepared(QStringLiteral(
            "SELECT id,parent,name,folders,known,device,inode,mtime,ctime,scope,own FROM entries "
            "WHERE kind=1 AND parent IN (") + QStringList(kDirectoryBatch, QStringLiteral("?")).join(',')
            + QLatin1Char(')'));
        {
            auto stored = sql("SELECT value FROM cache_info WHERE key='verification-epoch'");
            if (stored.next())
                verificationEpoch = stored.value(0).toString();
            stored.finish();
        }
        if (verificationEpoch.isEmpty()) {
            // Caches from versions before resumable verification carry
            // full-verification flags set by over-broad invalidations (every
            // inotify overflow, vault operation...). On big trees such a walk
            // restarted on every launch and never finished. Keep them as
            // approximate data; real changes still arrive through dirty paths.
            sql("UPDATE roots SET needs_verify=1 WHERE needs_verify>=2");
            beginVerificationEpoch();
        }
        if (work.invalidateAll) {
            sql("UPDATE roots SET needs_verify=2");
            beginVerificationEpoch();
        }
        for (const auto& path : work.invalidatedPaths) {
            sql("INSERT OR IGNORE INTO dirty_paths(path) VALUES(?)", { path });
            sql("UPDATE roots SET needs_verify=MAX(needs_verify,1) WHERE path='/' OR path=? "
                "OR substr(?,1,length(path)+1)=path||'/' OR substr(path,1,?)=?",
                {path, path, path.size()+1, path+'/' });
        }
        {
            // Totals cached before sparse-aware accounting summed logical
            // sizes, so a folder holding VM images could report terabytes on
            // a far smaller disk. Hint every file record large enough to
            // matter (>= 16 MiB keeps the hint list far below its overflow
            // budget); requests then reconcile them through the normal
            // dirty-path pass, which re-stats lazily per visible directory.
            auto done = sql("SELECT 1 FROM cache_info WHERE key='sparse-accounting'");
            const bool migrated = done.next();
            done.finish();
            if (!migrated) {
                sql("WITH RECURSIVE tree(id,path) AS (SELECT id,'' FROM entries WHERE id=1 "
                    "UNION ALL SELECT e.id,tree.path||'/'||e.name FROM entries e JOIN tree ON e.parent=tree.id "
                    "WHERE e.kind=1 OR (e.kind=2 AND e.bytes>=16777216)) "
                    "INSERT OR IGNORE INTO dirty_paths(path) "
                    "SELECT tree.path FROM tree JOIN entries x ON x.id=tree.id WHERE x.kind=2");
                sql("INSERT OR REPLACE INTO cache_info(key,value) VALUES('sparse-accounting','1')");
            }
        }
        // Same budget as the in-memory hints (DirectorySizeIndex): reconciling
        // tens of thousands of named directories is still far cheaper than a
        // full verification walk of every cached tree.
        auto pending = sql("SELECT 1 FROM dirty_paths LIMIT 1 OFFSET 65536");
        const bool overflow = pending.next();
        pending.finish();
        if (overflow) {
            // Hints for never-revisited locations accumulate across sessions.
            // Collapsing them into their directories keeps the next reader's
            // work proportional to those directories; marking every root for
            // verification turned a long-lived queue into a full-tree stat walk.
            QSet<QString> parents;
            auto rows = sql("SELECT path FROM dirty_paths");
            while (rows.next())
                parents.insert(QFileInfo(rows.value(0).toString()).absolutePath());
            rows.finish();
            sql("DELETE FROM dirty_paths");
            if (parents.size() > 65536) {
                sql("UPDATE roots SET needs_verify=2");
                beginVerificationEpoch();
            } else
                for (const auto& parent : parents)
                    sql("INSERT OR IGNORE INTO dirty_paths(path) VALUES(?)", { parent });
        }
        reconcileScopes();
        repairRemovableMediaScopes();
        sql("INSERT INTO cache_info(key,value) VALUES('scope-accounting','2') "
            "ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE value<>excluded.value");
        epoch = QUuid::createUuid().toString(QUuid::Id128);
        budget = wallTime();
    }
    ~Store()
    {
        byId = QSqlQuery();
        byName = QSqlQuery();
        insert = QSqlQuery();
        update = QSqlQuery();
        childTotals = QSqlQuery(); saveTotals = QSqlQuery(); anyChild = QSqlQuery();
        childBatch = QSqlQuery(); directoryBatch = QSqlQuery();
        unflaggedNames = QSqlQuery(); sharedBytes = QSqlQuery(); sharedReady = false;
        bulkInserts.clear();
        linkedBulkInserts.clear();
        if (db.isOpen()) {
            db.rollback();
            db.close();
        }
        db = { };
        QSqlDatabase::removeDatabase(connection);
    }
    void fail(const QString& message) { throw std::runtime_error(message.toStdString()); }
    void ensureColumn(const QString& table, const QString& name, const QString& definition)
    {
        auto info = sql("PRAGMA table_info(" + table + ')');
        while (info.next())
            if (info.value(1).toString() == name) return;
        info.finish();
        sql("ALTER TABLE " + table + " ADD COLUMN " + name + ' ' + definition);
    }
    QSqlQuery prepared(const QString& text)
    {
        QSqlQuery q(db);
        // Every result is read once, front to back. Qt otherwise keeps each
        // fetched row in a cache, which cost more than the queries themselves.
        q.setForwardOnly(true);
        if (!q.prepare(text))
            fail(q.lastError().text());
        return q;
    }
    void exec(QSqlQuery& q, const QVariantList& values = { })
    {
        for (int i = 0; i < values.size(); ++i)
            q.bindValue(i, values.at(i));
        if (!q.exec())
            fail(q.lastError().text());
    }
    QSqlQuery sql(const QString& text, const QVariantList& values = { })
    {
        auto q = prepared(text);
        exec(q, values);
        return q;
    }
    static Node read(const QSqlQuery& q)
    {
        Node n;
        n.id = q.value(0).toLongLong();
        n.parent = q.value(1).toLongLong();
        n.name = q.value(2).toString();
        n.kind = q.value(3).toInt();
        n.totals = { q.value(4).toLongLong(), q.value(5).toLongLong(), q.value(6).toLongLong(),
            q.value(7).toLongLong() };
        n.known = q.value(8).toBool();
        n.device = q.value(9).toString();
        n.inode = q.value(10).toString();
        n.modified = q.value(11).toLongLong();
        n.changed = q.value(12).toLongLong();
        n.verified = q.value(13).toString();
        n.scope = q.value(14).toInt();
        n.own = q.value(15).toLongLong();
        n.totals.links = q.value(16).toLongLong();
        return n;
    }
    Node node(qint64 id)
    {
        exec(byId, { id });
        Node n;
        if (byId.next())
            n = read(byId);
        byId.finish();
        return n;
    }
    Node child(qint64 parent, const QString& name)
    {
        exec(byName, { parent, name });
        Node n;
        if (byName.next())
            n = read(byName);
        byName.finish();
        return n;
    }
    Node lookup(const QString& path)
    {
        Node n = node(1);
        for (const auto& name : path.split('/', Qt::SkipEmptyParts)) {
            n = child(n.id, name);
            if (!n.id)
                break;
        }
        return n;
    }
    // udisks mounts removable drives below /run/media/<user>. /run itself is
    // tmpfs, but those nested mounts are real filesystems: classifying them as
    // virtual answered every request with "excluded", which the browser
    // re-requested forever (a busy worker reopening the index several times a
    // second for as long as a USB folder stayed open).
    bool removableMedia(const QString& path) const
    {
        if (!within(path, QStringLiteral("/run/media")))
            return false;
        for (const auto& mount : mountBoundaries)
            if (mount != QStringLiteral("/run/media") && within(mount, QStringLiteral("/run/media"))
                && within(path, mount))
                return true;
        return false;
    }
    int scopeFor(const QString& path, int previous = 0) const
    {
        if (!removableMedia(path))
            for (const auto& root : virtualRoots)
                if (within(path, root)) return 2;
        if (mountBoundaries.contains(path))
            return 1;
        // Scope 2 only ever comes from a virtual root. A record outside one
        // that still carries it is stale (e.g. written while removable media
        // below /run/media were still treated as virtual).
        return previous == 2 ? 0 : previous;
    }
    // Older versions recorded directories on removable media as virtual
    // (scope 2). verifyTree() never descends into such children and they
    // contribute nothing to their parent, so Properties reported them as
    // unavailable and the drive's total missed them. Repair each mounted drive
    // once: reset the records, restore their contribution and re-verify.
    void repairRemovableMediaScopes()
    {
        for (const auto& mount : mountBoundaries) {
            if (!removableMedia(mount))
                continue;
            const Node volume = lookup(mount);
            if (!volume.id)
                continue;
            const QString key = QStringLiteral("removable-scope:") + QString::number(volume.id);
            auto done = sql("SELECT 1 FROM cache_info WHERE key=?", { key });
            const bool repaired = done.next();
            done.finish();
            if (repaired)
                continue;
            QList<qint64> stale;
            // Breadth-first, so a parent is repaired before its children and
            // each child's contribution then reaches the volume total.
            auto rows = sql("WITH RECURSIVE sub(id) AS (SELECT id FROM entries WHERE parent=? "
                            "UNION ALL SELECT e.id FROM entries e JOIN sub s ON e.parent=s.id) "
                            "SELECT s.id FROM sub s JOIN entries e ON e.id=s.id WHERE e.scope=2",
                { volume.id });
            while (rows.next())
                stale.push_back(rows.value(0).toLongLong());
            rows.finish();
            for (const auto id : std::as_const(stale)) {
                Node n = node(id);
                if (n.scope != 2)
                    continue;
                const auto before = n.contribution();
                sql("UPDATE entries SET scope=0 WHERE id=?", { id });
                n.scope = 0;
                propagate(n.parent, n.contribution() - before);
                // A scan reuses a known, unchanged directory without descending
                // into it. Mark the path up to the volume incomplete so the next
                // request lists exactly these directories; complete siblings
                // are still reused.
                for (qint64 ancestor = n.parent; ancestor;) {
                    const Node a = node(ancestor);
                    if (!a.id)
                        break;
                    sql("UPDATE entries SET known=0 WHERE id=?", { ancestor });
                    if (ancestor == volume.id || a.scope)
                        break;
                    ancestor = a.parent;
                }
            }
            sql("INSERT OR REPLACE INTO cache_info(key,value) VALUES(?,'1')", { key });
        }
    }
    void reconcileScopes()
    {
        auto paths = mountBoundaries.values();
        paths.append(virtualRoots.values());
        paths.removeDuplicates();
        std::sort(paths.begin(), paths.end(), [](const auto& a, const auto& b) { return a.size() < b.size(); });
        for (const auto& path : paths) {
            Node n = lookup(path);
            const int scope = scopeFor(path, n.scope);
            if (!n.id || n.scope == scope)
                continue;
            const auto before = n.contribution();
            sql("UPDATE entries SET scope=? WHERE id=?", { scope, n.id });
            n.scope = scope;
            // Keep the volume's own records, but remove its whole contribution
            // from every enclosing local directory, including legacy caches.
            propagate(n.parent, n.contribution() - before);
        }
    }
    void propagate(qint64 id, const Totals& delta)
    {
        if (!delta.bytes && !delta.files && !delta.folders && !delta.unknowns && !delta.links)
            return;
        while (id) {
            const Node n = node(id);
            sql("UPDATE entries SET bytes=bytes+?,files=files+?,folders=folders+?,unknowns=unknowns+?,"
                "links=links+? WHERE id=?",
                { delta.bytes, delta.files, delta.folders, delta.unknowns, delta.links, id });
            if (n.scope)
                break;
            id = n.parent;
        }
    }
    void erase(qint64 id)
    {
        sql("WITH RECURSIVE gone(id) AS (SELECT ? UNION ALL SELECT e.id FROM entries e JOIN gone g ON "
            "e.parent=g.id) "
            "DELETE FROM entries WHERE id IN (SELECT id FROM gone)",
            { id });
    }
    // Whether "0 blocks" can be believed for files on this device; asked of
    // the filesystem once per device (fd, or path when there is none).
    void filesystemOf(dev_t dev, int fd, const QString& path = { })
    {
        if (deviceKnown && dev == lastDevice)
            return;
        auto found = reportsBlocks.find(dev);
        if (found == reportsBlocks.end()) {
            struct statfs fs { };
            const bool ok = fd >= 0 ? ::fstatfs(fd, &fs) == 0
                                    : ::statfs(QFile::encodeName(path).constData(), &fs) == 0;
            found = reportsBlocks.emplace(dev, !ok || directorySizeReportsBlocks(long(fs.f_type))).first;
        }
        deviceKnown = true;
        lastDevice = dev;
        trustZeroBlocks = found->second;
    }
    // Bytes on disk of an entry that is not a directory.
    qint64 disk(const struct stat& info) const { return directorySizeDiskBytes(info, trustZeroBlocks); }
    // The running figure shown while a tree is scanned is a lower bound. A
    // file with several names adds an equal share per name, so the figure
    // never passes the final total however many of those names turn up.
    qint64 progressBytes(const struct stat& info) const
    {
        return disk(info) / (info.st_nlink > 1 ? qint64(info.st_nlink) : 1);
    }
    // A file with several names occupies its blocks once however many of
    // them a tree holds. Such names are marked so that shared() finds them.
    static bool severalNames(const struct stat& info, qint64 bytes)
    {
        return S_ISREG(info.st_mode) && info.st_nlink > 1 && bytes > 0;
    }
    // A name recorded while its file had no other is marked when another
    // name of the same file turns up: nothing else would look at it again
    // (its own directory did not change).
    void markOtherNames(const QString& device, const QString& inode, qint64 except)
    {
        exec(unflaggedNames, { device, inode });
        struct Name { qint64 id, parent; int scope; };
        std::vector<Name> names;
        while (unflaggedNames.next())
            if (unflaggedNames.value(0).toLongLong() != except)
                names.push_back({ unflaggedNames.value(0).toLongLong(), unflaggedNames.value(1).toLongLong(),
                    unflaggedNames.value(2).toInt() });
        unflaggedNames.finish();
        for (const auto& name : names) {
            sql("UPDATE entries SET links=1 WHERE id=?", { name.id });
            if (!name.scope)
                propagate(name.parent, { 0, 0, 0, 0, 1 });
        }
    }
    Node upsert(qint64 parent, const QString& name, const struct stat& info, bool seen = true,
        const Node* existing = nullptr, int scope = -1)
    {
        Node old = existing ? *existing : child(parent, name);
        if (scope < 0) scope = old.scope;
        const int kind = S_ISDIR(info.st_mode) ? 1 : S_ISREG(info.st_mode) ? 2 : 0;
        if (old.id
            && (old.kind != kind
                || (kind == 1 && (old.device != device(info) || old.inode != inode(info))))) {
            erase(old.id);
            old = { };
        }
        // A directory starts with its own blocks; its contents are added by
        // recompute(). Anything else occupies exactly its blocks.
        const qint64 own = kind == 1 ? blocks(info) : 0;
        const qint64 bytes = kind == 1 ? own : disk(info);
        const bool shared = kind == 2 && severalNames(info, bytes);
        if (!old.id) {
            if (shared)
                countLinkedName();
            exec(insert,
                { parent, name, kind, bytes, kind == 2 ? 1 : 0,
                    kind == 1 ? 1 : 0, kind != 1, device(info), inode(info), stamp(info.st_mtim),
                    stamp(info.st_ctim), seen ? epoch : QString(), scope, own, shared ? 1 : 0 });
            Node n;
            n.id = insert.lastInsertId().toLongLong();
            insert.finish();
            n.parent = parent;
            n.name = name;
            n.kind = kind;
            n.scope = scope;
            n.totals = { bytes, kind == 2 ? 1 : 0, 0, kind == 1 ? 1 : 0, shared ? 1 : 0 };
            n.known = kind != 1;
            n.device = device(info);
            n.inode = inode(info);
            n.modified = stamp(info.st_mtim);
            n.changed = stamp(info.st_ctim);
            n.own = own;
            if (shared)
                markOtherNames(n.device, n.inode, n.id);
            return n;
        }
        exec(update,
            { device(info), inode(info), stamp(info.st_mtim), stamp(info.st_ctim), seen ? epoch : QString(), scope,
                old.id });
        update.finish();
        old.device = device(info);
        old.scope = scope;
        old.inode = inode(info);
        old.modified = stamp(info.st_mtim);
        old.changed = stamp(info.st_ctim);
        if (kind == 1) {
            if (old.own != own) {
                sql("UPDATE entries SET own=?,bytes=bytes+? WHERE id=?", { own, own - old.own, old.id });
                old.totals.bytes += own - old.own;
                old.own = own;
            }
            return old;
        }
        const qint64 flag = shared ? 1 : 0;
        if (old.totals.bytes != bytes || old.totals.links != flag) {
            sql("UPDATE entries SET bytes=?,links=? WHERE id=?", { bytes, flag, old.id });
            const bool newlyShared = shared && !old.totals.links;
            old.totals.bytes = bytes;
            old.totals.links = flag;
            if (newlyShared)
                markOtherNames(old.device, old.inode, old.id);
        }
        return old;
    }
    void insertLeaf(qint64 parent, const QString& name, const struct stat& info, int scope)
    {
        const bool regular = S_ISREG(info.st_mode);
        const qint64 bytes = disk(info);
        const bool shared = severalNames(info, bytes);
        // Names of files with several names are the exception: they go in a
        // list of their own, so that the ordinary row binds nothing for them.
        (shared ? pendingLinkedLeaves : pendingLeaves).append(QVariantList{parent, name, regular ? 2 : 0,
            bytes, regular ? 1 : 0, 0, true,
            device(info), inode(info), stamp(info.st_mtim), stamp(info.st_ctim), epoch, scope});
        // One look per file is enough while listing: the names met from here
        // on are marked as they are recorded. (A build tree or a package
        // store repeats a few files under thousands of names.)
        if (shared && lookedUpNames.insert({ info.st_dev, info.st_ino }).second) {
            markOtherNames(device(info), inode(info), 0);
            if (lookedUpNames.size() > 32768)
                lookedUpNames.clear(); // bounded; a repeated look is only slower
        }
        if (pendingLeaves.size() == 64 * kLeafColumns) flushLeaves(pendingLeaves, false);
        if (pendingLinkedLeaves.size() == 64 * kLeafColumns) flushLeaves(pendingLinkedLeaves, true);
    }
    // Once is enough until shared() next keeps an answer: a work is a single
    // transaction, so the count and the names it stands for appear together.
    void countLinkedName()
    {
        if (linkedCounted)
            return;
        sql("UPDATE cache_info SET value=value+1 WHERE key='linked-names'");
        linkedCounted = true;
    }
    void flushLeaves()
    {
        flushLeaves(pendingLeaves, false);
        flushLeaves(pendingLinkedLeaves, true);
    }
    void flushLeaves(QVariantList& pending, bool linked)
    {
        if (pending.isEmpty()) return;
        if (linked)
            countLinkedName();
        const int rows = pending.size() / kLeafColumns;
        auto& statements = linked ? linkedBulkInserts : bulkInserts;
        auto query = statements.find(rows);
        if (query == statements.end()) {
            QStringList values;
            for (int i = 0; i < rows; ++i)
                values.append(linked ? QStringLiteral("(?,?,?,?,?,?,?,?,?,?,?,?,?,1)")
                                     : QStringLiteral("(?,?,?,?,?,?,?,?,?,?,?,?,?,0)"));
            query = statements.emplace(rows, prepared(
                "INSERT INTO entries(parent,name,kind,bytes,files,unknowns,known,device,inode,mtime,ctime,seen,scope,links) VALUES "
                + values.join(','))).first;
        }
        exec(query->second, pending);
        query->second.finish();
        pending.clear();
    }
    Node ensureDirectory(const QString& path)
    {
        Node n = node(1);
        QString partial;
        for (const auto& name : path.split('/', Qt::SkipEmptyParts)) {
            partial += '/' + name;
            Node next = child(n.id, name);
            if (!next.id) {
                struct stat st { };
                if (::stat(QFile::encodeName(partial).constData(), &st) != 0 || !S_ISDIR(st.st_mode))
                    return { };
                next = upsert(n.id, name, st, false, &next, scopeFor(partial));
                propagate(n.id, next.contribution());
            }
            if (next.kind != 1)
                return { };
            n = next;
        }
        return n;
    }
    void recompute(qint64 id, bool known)
    {
        exec(childTotals, {id});
        childTotals.next();
        const QVariantList values{childTotals.value(0), childTotals.value(1), childTotals.value(2),
            childTotals.value(3).toLongLong() + (known ? 0 : 1), childTotals.value(4), known, work.session, id};
        childTotals.finish();
        exec(saveTotals, values);
        saveTotals.finish();
    }
    void checkpoint()
    {
        if (work.cancelled->load(std::memory_order_relaxed))
            throw std::runtime_error("Cancelled");
        if (++batch < 128)
            return;
        batch = 0;
        // Wall time, not thread CPU time: on FUSE (ntfs-3g, sshfs) and network
        // filesystems the cost is in the filesystem daemon while this thread
        // waits. Periodic pauses leave that daemon free for directory listings
        // and keep unattended scans from pinning a core. An open Properties
        // dialog (foreground demand) runs at full speed.
        const auto now = wallTime();
        const auto elapsed = now - budget;
        if (elapsed < 16000000)
            return;
        const bool foreground = work.demand && work.demand->load(std::memory_order_relaxed) > 0;
        if (!foreground) {
            if (work.ioBusy && work.ioBusy->load(std::memory_order_relaxed))
                QThread::msleep(work.backgroundWarmup ? 112 : 40);
            else if (work.backgroundWarmup)
                QThread::msleep(112); // unattended startup fill: ~1/8 of a core
            else
                QThread::msleep(maintenance ? 48 : 16);
        }
        budget = wallTime();
    }
    // verifyTree marks a directory whose whole subtree it finished checking
    // with a distinct value, so an interrupted verification resumes instead of
    // restarting. A plain session value only says the directory was listed.
    // A finished verifyTree subtree is marked with the current verification
    // epoch, which survives restarts: an interrupted full verification resumes
    // where it stopped instead of re-statting millions of files every launch.
    // A new global invalidation starts a new epoch. The session suffix keeps
    // "verified in this session" (ready state) distinct from "resumable".
    QString epochTreePrefix() const { return QStringLiteral("tree:") + verificationEpoch + QLatin1Char(':'); }
    QString treeMarker() const
    {
        return verificationEpoch.isEmpty() ? work.session + QStringLiteral("/tree") : epochTreePrefix() + work.session;
    }
    bool verifiedNow(const Node& n) const { return n.verified == work.session || n.verified == treeMarker(); }
    bool verifiedThisEpoch(const Node& n) const
    {
        return n.verified == treeMarker() || (!verificationEpoch.isEmpty() && n.verified.startsWith(epochTreePrefix()));
    }
    void beginVerificationEpoch()
    {
        verificationEpoch = QUuid::createUuid().toString(QUuid::Id128);
        sql("INSERT INTO cache_info(key,value) VALUES('verification-epoch',?) "
            "ON CONFLICT(key) DO UPDATE SET value=excluded.value", { verificationEpoch });
    }
    void watch(const QString&, const struct stat&) {} // watches belong only to visible subscriptions
    // Keeps a directory's total in step with its own blocks. The caller
    // carries the difference on to the ancestors.
    void setOwn(qint64 id, qint64 own)
    {
        sql("UPDATE entries SET bytes=bytes+?-own,own=? WHERE id=? AND own<>?", { own, own, id, own });
    }
    void scan(const QString& path, bool recursive)
    {
        if (scopeFor(path) == 2)
            return;
        Node root = ensureDirectory(path);
        if (!root.id)
            return;
        const Node before = root;
        recursive = recursive || !root.known;
        struct stat initialInfo { };
        const bool rootIdentified = ::stat(QFile::encodeName(path).constData(), &initialInfo) == 0;
        if (rootIdentified && S_ISDIR(initialInfo.st_mode))
            setOwn(root.id, blocks(initialInfo));
        struct Frame {
            qint64 id;
            QString path;
            DIR* dir;
            bool recursive;
            std::pair<dev_t, ino_t> identity;
            bool readable = true;
            bool fresh = false;
        };
        std::vector<Frame> stack;
        std::set<std::pair<dev_t, ino_t>> ancestors;
        const auto push = [&](qint64 id, const QString& p, int fd, bool deep) {
            struct stat info { };
            if (fd < 0 || ::fstat(fd, &info) != 0 || !S_ISDIR(info.st_mode)
                || ancestors.count({ info.st_dev, info.st_ino })) {
                if (fd >= 0)
                    ::close(fd);
                sql("UPDATE entries SET unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 END,known=0 WHERE "
                    "id=?",
                    { id });
                return false;
            }
            DIR* dir = ::fdopendir(fd);
            if (!dir) {
                ::close(fd);
                sql("UPDATE entries SET unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 END,known=0 WHERE "
                    "id=?",
                    { id });
                return false;
            }
            watch(p, info);
            ancestors.insert({ info.st_dev, info.st_ino });
            exec(anyChild, {id});
            const bool fresh = !anyChild.next();
            anyChild.finish();
            stack.push_back({ id, p, dir, deep, { info.st_dev, info.st_ino }, true, fresh });
            ++result.directoryListings;
            return true;
        };
        push(root.id, path,
            ::open(QFile::encodeName(path).constData(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC),
            recursive);
        try {
            while (!stack.empty()) {
                checkpoint();
                const auto frame = stack.back();
                if (frame.path == ownDirectory) {
                    ::closedir(frame.dir);
                    ancestors.erase(frame.identity);
                    stack.pop_back();
                    recompute(frame.id, true);
                    continue;
                }
                errno = 0;
                dirent* entry = ::readdir(frame.dir);
                if (!entry) {
                    const bool complete = errno == 0 && frame.readable;
                    flushLeaves(); // Publish this directory's leaves before summing its children.
                    ::closedir(frame.dir);
                    ancestors.erase(frame.identity);
                    stack.pop_back();
                    if (complete && !frame.fresh) {
                        // A vanished mount is unavailable, not an empty directory.
                        sql("UPDATE entries SET seen=?,unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 "
                            "END,known=0 "
                            "WHERE parent=? AND seen<>? AND kind=1 AND device<>?",
                            { epoch, frame.id, epoch, QString::number(qulonglong(frame.identity.first)) });
                        sql("WITH RECURSIVE gone(id) AS (SELECT id FROM entries WHERE parent=? AND (seen IS "
                            "NULL OR seen<>?) "
                            "UNION ALL SELECT e.id FROM entries e JOIN gone g ON e.parent=g.id) DELETE FROM "
                            "entries WHERE id IN (SELECT id FROM gone)",
                            { frame.id, epoch });
                    }
                    recompute(frame.id, complete);
                    continue;
                }
                if (!std::strcmp(entry->d_name, ".") || !std::strcmp(entry->d_name, ".."))
                    continue;
                const QString name = QFile::decodeName(entry->d_name);
                const QString childPath = QDir(frame.path).filePath(name);
                if (mountBoundaries.contains(childPath) || scopeFor(childPath) == 2) {
                    // Independent volumes never contribute to an enclosing
                    // directory, so their metadata is useless here. A stat can
                    // wake a disk, and an automount placeholder (autofs) or a
                    // remounted FUSE/network volume reports a different device,
                    // which used to erase the whole cached volume tree and force
                    // a full rescan on the next visit. Volume records are only
                    // created and verified when the volume itself is requested.
                    if (!frame.fresh)
                        sql("UPDATE entries SET seen=? WHERE parent=? AND name=?", {epoch, frame.id, name});
                    continue;
                }
                struct stat info { };
                if (directoryMetadataAt(::dirfd(frame.dir), entry->d_name, &info) != 0) {
                    if (errno == ENOENT || errno == ENOTDIR)
                        continue;
                    // Preserve an existing inaccessible child; deletion is decided
                    // by a successful directory listing, never by a failed stat.
                    sql("UPDATE entries SET seen=? WHERE parent=? AND name=?",
                        { epoch, frame.id, QFile::decodeName(entry->d_name) });
                    stack.back().readable = false;
                    continue;
                }
                ++result.fileStats;
                filesystemOf(info.st_dev, ::dirfd(frame.dir));
                if (frame.fresh && !S_ISDIR(info.st_mode)) {
                    const int scope = scopeFor(childPath);
                    insertLeaf(frame.id, name, info, scope);
                    if (!scope && S_ISREG(info.st_mode)) {
                        work.progress->bytes.fetch_add(progressBytes(info), std::memory_order_relaxed);
                        work.progress->files.fetch_add(1, std::memory_order_relaxed);
                    }
                    continue;
                }
                const Node old = frame.fresh ? Node { } : child(frame.id, name);
                if (old.id && old.kind == 1 && old.device != QString::number(qulonglong(frame.identity.first))
                    && device(info) == QString::number(qulonglong(frame.identity.first))) {
                    sql("UPDATE entries SET seen=?,unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 "
                        "END,known=0 WHERE id=?",
                        { epoch, old.id });
                    continue;
                }
                const Node current = upsert(frame.id, name, info, true, &old, scopeFor(childPath, old.scope));
                if (current.scope)
                    continue;
                if (current.kind == 2) {
                    work.progress->bytes.fetch_add(progressBytes(info), std::memory_order_relaxed);
                    work.progress->files.fetch_add(1, std::memory_order_relaxed);
                } else if (current.kind == 1) {
                    work.progress->folders.fetch_add(1, std::memory_order_relaxed);
                    const bool sameIdentity = old.device == device(info) && old.inode == inode(info);
                    if (old.known && sameIdentity && (verifiedNow(old) || reuseCached)
                        && old.modified == stamp(info.st_mtim) && old.changed == stamp(info.st_ctim))
                        continue;
                    if (frame.recursive || !old.known || old.device != device(info)
                        || old.inode != inode(info) || old.modified != stamp(info.st_mtim))
                        push(current.id, childPath,
                            ::openat(::dirfd(frame.dir), entry->d_name,
                                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC),
                            frame.recursive || !old.known);
                }
            }
        } catch (const std::runtime_error& error) {
            if (work.cancelled->load(std::memory_order_relaxed) && std::strcmp(error.what(), "Cancelled") == 0) {
                try {
                    // Keep completed subtrees when yielding to navigation, for
                    // visible requests as well as startup work: rolling back
                    // made every quick folder change restart the same tree.
                    // Open frames retain their rows but never a completed total.
                    flushLeaves();
                    for (auto frame = stack.rbegin(); frame != stack.rend(); ++frame)
                        recompute(frame->id, false);
                    const auto partial = node(root.id);
                    propagate(partial.parent, partial.contribution() - before.contribution());
                    if (!db.commit()) fail(db.lastError().text());
                } catch (...) {
                    for (const auto& frame : stack) ::closedir(frame.dir);
                    throw;
                }
            }
            for (const auto& frame : stack)
                ::closedir(frame.dir);
            throw;
        } catch (...) {
            for (const auto& frame : stack) ::closedir(frame.dir);
            throw;
        }
        struct stat rootInfo { };
        if (::stat(QFile::encodeName(path).constData(), &rootInfo) == 0) {
            if (rootIdentified
                && (rootInfo.st_dev != initialInfo.st_dev || rootInfo.st_ino != initialInfo.st_ino)) {
                sql("UPDATE entries SET known=0,unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 "
                    "END,verified='' WHERE id=?",
                    { root.id });
                result.changedDirectories.push_back(path);
            } else {
                sql("UPDATE entries SET device=?,inode=?,mtime=?,ctime=? WHERE id=?",
                    { device(rootInfo), inode(rootInfo), stamp(rootInfo.st_mtim), stamp(rootInfo.st_ctim),
                        root.id });
                setOwn(root.id, blocks(rootInfo)); // a listing that added entries may have grown it
            }
        }
        root = node(root.id);
        propagate(root.parent, root.contribution() - before.contribution());
    }
    bool accessibleRoot(const QString& path, const Node& n)
    {
        struct stat st { };
        if (::stat(QFile::encodeName(path).constData(), &st) != 0 || !S_ISDIR(st.st_mode))
            return false;
        if (n.scope == 1 && !n.device.isEmpty() && n.device != device(st))
            return false;
        auto q = sql("SELECT mount FROM roots WHERE node=? LIMIT 1", { n.id });
        if (q.next() && !q.value(0).toString().isEmpty()) {
            const auto oldMount = q.value(0).toString();
            if (QStorageInfo(path).rootPath() != oldMount)
                return false;
        }
        return true;
    }
    // How much of a cached tree verifyTree() compares with the disk.
    enum class Verify {
        // Event coverage was lost: stat every file, but skip subtrees already
        // finished in this verification epoch so an interrupted walk resumes.
        Resume,
        // Explicit Refresh, or a tree small enough to be exact on every visit:
        // stat every file and skip nothing. (Resume used to serve Refresh too.
        // The epoch outlives sessions, so a tree verified once was never
        // looked at again and Refresh silently did nothing.)
        Files,
    };
    void verifyTree(const QString& path, Verify mode = Verify::Resume)
    {
        if (scopeFor(path) == 2)
            return;
        // Stream existing records in small batches. Unchanged files need one
        // stat, no per-file SELECT/UPDATE and no readdir of their directory.
        // Directory timestamps alone cannot detect offline file-size changes.
        struct Frame {
            QString path;
            Node root;
            int fd = -1;
            qint64 cursor = 0;
            QList<Node> children;
            qsizetype next = 0;
            bool listed = false;
            bool exhausted = false;
        };
        std::vector<Frame> stack;
        const auto push = [&](const QString& currentPath, Node root) {
            struct stat info { };
            const int fd = ::open(QFile::encodeName(currentPath).constData(),
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (fd < 0 || ::fstat(fd, &info) != 0 || !root.known
                || root.device != device(info) || root.inode != inode(info)) {
                if (fd >= 0) ::close(fd);
                scan(currentPath, true);
                return;
            }
            watch(currentPath, info);
            const bool changed = root.modified != stamp(info.st_mtim) || root.changed != stamp(info.st_ctim)
                || root.own != blocks(info);
            if (!changed && mode == Verify::Resume && verifiedThisEpoch(root)) {
                ::close(fd); // already verified in this verification epoch
                return;
            }
            if (changed) {
                scan(currentPath, false);
                root = node(root.id);
            }
            stack.push_back({ currentPath, root, fd, 0, { }, 0, changed });
        };
        push(path, lookup(path));
        try {
            while (!stack.empty()) {
                checkpoint();
                auto& frame = stack.back();
                if (frame.next >= frame.children.size()) {
                    frame.children.clear(); frame.next = 0;
                    if (!frame.exhausted) {
                        exec(childBatch, { frame.root.id, frame.cursor });
                        while (childBatch.next()) frame.children.push_back(read(childBatch));
                        childBatch.finish();
                        frame.exhausted = frame.children.size() < 64; // no further batch to ask for
                    }
                    if (frame.children.isEmpty()) {
                        struct stat info { };
                        if (::fstat(frame.fd, &info) == 0
                            && (frame.root.modified != stamp(info.st_mtim) || frame.root.changed != stamp(info.st_ctim)))
                            result.changedDirectories.push_back(frame.path);
                        // Repeated visits within a session leave the record alone.
                        if (frame.root.verified != treeMarker())
                            sql("UPDATE entries SET verified=? WHERE id=?", { treeMarker(), frame.root.id });
                        ::close(frame.fd);
                        stack.pop_back();
                        continue;
                    }
                    frame.cursor = frame.children.last().id;
                }
                const Node child = frame.children.at(frame.next++);
                if (child.kind == 1) {
                    const QString childPath = QDir(frame.path).filePath(child.name);
                    if (childPath != ownDirectory && !child.scope) push(childPath, child);
                    continue;
                }
                if (frame.listed || child.kind != 2)
                    continue;
                struct stat info { };
                ++result.fileStats;
                const bool found = directoryMetadataAt(frame.fd, QFile::encodeName(child.name).constData(), &info) == 0;
                if (found)
                    filesystemOf(info.st_dev, frame.fd);
                if (!found
                    || !S_ISREG(info.st_mode) || child.device.toULongLong() != quint64(info.st_dev)
                    || child.inode.toULongLong() != quint64(info.st_ino)
                    || child.modified != stamp(info.st_mtim) || child.changed != stamp(info.st_ctim)
                    || child.totals.bytes != disk(info))
                    updatePath(QDir(frame.path).filePath(child.name));
            }
        } catch (...) {
            for (const auto& frame : stack) ::close(frame.fd);
            // Keep finished subtrees when navigation interrupts verification;
            // the next attempt skips them. (A nested scan may already have
            // committed; a second commit is then a harmless no-op.)
            if (work.cancelled->load(std::memory_order_relaxed) && db.isOpen())
                db.commit();
            throw;
        }
    }
    // Compares a cached tree with the disk by its directories alone: one stat
    // per cached directory and a listing for each one whose timestamps moved.
    // Creating, deleting or renaming an entry always changes the timestamps of
    // its directory, at any depth, so this finds every such change made behind
    // our back (a shell, another file manager, a build) without touching a
    // single file. Only sizes changed in place stay approximate until Refresh.
    void compareDirectories(const QString& path)
    {
        if (scopeFor(path) == 2)
            return;
        const Node root = lookup(path);
        if (!root.id || !root.known) {
            scan(path, true);
            return;
        }
        struct Pending {
            qint64 id;
            QString path;
        };
        struct Changed {
            QString path;
            bool rebuild;
        };
        // Only directories that have subdirectories wait here, depth first.
        std::vector<Pending> pending;
        std::vector<Changed> changed;
        // Returns whether the subdirectories of this one remain to be compared.
        const auto compare = [&](const Node& n, const QString& current) {
            const QByteArray native = QFile::encodeName(current);
            struct stat info { };
            ++result.directoryStats;
            if (directoryMetadataAt(AT_FDCWD, native.constData(), &info) != 0 || !S_ISDIR(info.st_mode))
                return false; // gone or replaced: its parent changed as well and lists it
            if (!n.known || n.device != device(info) || n.inode != inode(info)) {
                // Unreadable directories stay unknown; asking again learns nothing.
                if (n.known || ::access(native.constData(), R_OK | X_OK) == 0)
                    changed.push_back({ current, true });
                return false; // rebuilt as a whole
            }
            if (n.modified != stamp(info.st_mtim) || n.changed != stamp(info.st_ctim) || n.own != blocks(info))
                changed.push_back({ current, false });
            return n.totals.folders > 0;
        };
        // Listings run between statements, never while one is being read.
        const auto apply = [&] {
            for (const auto& entry : changed) {
                checkpoint();
                scan(entry.path, entry.rebuild);
            }
            changed.clear();
        };
        try {
            if (compare(root, path))
                pending.push_back({ root.id, path });
            apply();
            QHash<qint64, QString> parents;
            QVariantList ids;
            while (!pending.empty()) {
                parents.clear();
                ids.clear();
                while (!pending.empty() && ids.size() < kDirectoryBatch) {
                    ids.push_back(pending.back().id);
                    parents.insert(pending.back().id, std::move(pending.back().path));
                    pending.pop_back();
                }
                while (ids.size() < kDirectoryBatch)
                    ids.push_back(QVariant(QMetaType::fromType<qint64>())); // NULL matches no parent
                exec(directoryBatch, ids);
                while (directoryBatch.next()) {
                    checkpoint();
                    Node child;
                    child.id = directoryBatch.value(0).toLongLong();
                    child.parent = directoryBatch.value(1).toLongLong();
                    child.name = directoryBatch.value(2).toString();
                    child.kind = 1;
                    child.totals.folders = directoryBatch.value(3).toLongLong();
                    child.known = directoryBatch.value(4).toBool();
                    child.device = directoryBatch.value(5).toString();
                    child.inode = directoryBatch.value(6).toString();
                    child.modified = directoryBatch.value(7).toLongLong();
                    child.changed = directoryBatch.value(8).toLongLong();
                    child.scope = directoryBatch.value(9).toInt();
                    child.own = directoryBatch.value(10).toLongLong();
                    if (child.scope)
                        continue; // mounted and virtual filesystems are accounted for on their own
                    const auto parent = parents.constFind(child.parent);
                    if (parent == parents.cend())
                        continue;
                    const QString childPath = (parent->endsWith(QLatin1Char('/')) ? *parent : *parent + QLatin1Char('/'))
                        + child.name;
                    if (childPath == ownDirectory)
                        continue;
                    if (compare(child, childPath))
                        pending.push_back({ child.id, childPath });
                }
                directoryBatch.finish();
                apply();
            }
        } catch (...) {
            directoryBatch.finish();
            // Keep the listings already applied when navigation interrupts.
            if (work.cancelled->load(std::memory_order_relaxed) && db.isOpen())
                db.commit();
            throw;
        }
    }
    bool needsVerification(const QString& path)
    {
        // A named change is reconciled through dirty_paths. Only loss of event
        // coverage (or explicit Refresh) warrants walking an entire cached tree.
        // Legacy value 1 is deliberately treated as approximate cached data.
        auto rows = sql("SELECT path FROM roots WHERE needs_verify>=2");
        while (rows.next())
            if (within(rows.value(0).toString(), path)) return true;
        return false;
    }
    void updatePath(const QString& path)
    {
        if (scopeFor(path) == 2)
            return;
        // A hint naming a mountpoint (autofs expiry, remount) must not replace
        // the volume's record with the placeholder's device and erase its tree.
        if (mountBoundaries.contains(path) && !work.requested.contains(path))
            return;
        if (path == "/") {
            const auto root = lookup(path);
            struct stat st {};
            if (::lstat("/", &st) == 0 && (root.modified != stamp(st.st_mtim) || root.changed != stamp(st.st_ctim)))
                scan(path, false);
            return;
        }
        const QString parentPath = QFileInfo(path).absolutePath();
        Node parent = lookup(parentPath);
        if (!parent.id || parent.kind != 1)
            return;
        struct stat parentInfo { };
        if (::stat(QFile::encodeName(parentPath).constData(), &parentInfo) != 0
            || !S_ISDIR(parentInfo.st_mode))
            return;
        if (parent.device != device(parentInfo) && parent.device != node(parent.parent).device) {
            sql("UPDATE entries SET unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 END,known=0 WHERE id=?",
                { parent.id });
            if (parent.known)
                propagate(parent.parent, { 0, 0, 0, 1 });
            return;
        }
        if (parent.device != device(parentInfo) || parent.inode != inode(parentInfo)) {
            scan(parentPath, true);
            return;
        }
        // An entry that came or went can grow or shrink the directory itself.
        if (parent.own != blocks(parentInfo)) {
            const Node before = parent;
            setOwn(parent.id, blocks(parentInfo));
            parent = node(parent.id);
            propagate(parent.parent, parent.contribution() - before.contribution());
        }
        const QString name = QFileInfo(path).fileName();
        const Node old = child(parent.id, name);
        struct stat info { };
        if (::lstat(QFile::encodeName(path).constData(), &info) != 0) {
            if (errno != ENOENT && errno != ENOTDIR)
                return;
            // An unmounted volume can lose its mountpoint altogether. Its
            // independent cached total must not be treated as deleted contents.
            if (old.scope == 1)
                return;
            if (old.id) {
                erase(old.id);
                propagate(parent.id, Totals { } - old.contribution());
            }
            return;
        }
        ++result.fileStats;
        if (old.id && old.kind == 1 && old.device != parent.device && device(info) == parent.device) {
            sql("UPDATE entries SET unknowns=unknowns+CASE WHEN known=1 THEN 1 ELSE 0 END,known=0 WHERE id=?",
                { old.id });
            if (old.known && !old.scope)
                propagate(parent.id, { 0, 0, 0, 1 });
            return;
        }
        filesystemOf(info.st_dev, -1, parentPath);
        if (old.id && old.device == device(info) && old.inode == inode(info)
            && old.modified == stamp(info.st_mtim) && old.changed == stamp(info.st_ctim)
            && (old.kind == 1 ? old.own == blocks(info) : old.totals.bytes == disk(info)))
            return;
        const Node next = upsert(parent.id, name, info, false, &old, scopeFor(path, old.scope));
        propagate(parent.id, next.contribution() - old.contribution());
        if (next.kind == 1 && (!next.scope || work.requested.contains(path)))
            scan(path, !old.known || old.inode != next.inode || old.device != next.device);
        // Hard-link writes change every indexed directory entry referring to
        // this inode, including peers outside the directory that notified us.
        if (next.kind == 2)
            updatePeers(next, info);
    }
    QString pathOf(qint64 id)
    {
        QStringList names;
        for (int depth = 0; id > 1 && depth < 4096; ++depth) {
            const Node n = node(id);
            if (!n.id)
                return { };
            names.prepend(n.name);
            id = n.parent;
        }
        return id == 1 ? QLatin1Char('/') + names.join(QLatin1Char('/')) : QString();
    }
    void updatePeers(const Node& next, const struct stat& info)
    {
        // A file with one link has no other name. Inode numbers are reused as
        // soon as a file is deleted, so a record of a file removed behind our
        // back often carries the number of a file created later; treating it
        // as a hard link copied the new file's size into it (a deleted script
        // was listed with the 18 GiB of an unrelated disk image).
        if (info.st_nlink < 2)
            return;
        auto peers = sql(
            QString("SELECT %1 FROM entries WHERE kind=2 AND device=? AND inode=? AND id<>?").arg(columns),
            { next.device, next.inode, next.id });
        QList<Node> changed;
        while (peers.next()) {
            const Node peer = read(peers);
            if (peer.totals.bytes != next.totals.bytes)
                changed.push_back(peer);
        }
        peers.finish();
        for (const auto& peer : changed) {
            // The same inode number is not proof either: the recorded name
            // must still lead to this very file.
            struct stat current { };
            const QString peerPath = pathOf(peer.id);
            if (peerPath.isEmpty() || ::lstat(QFile::encodeName(peerPath).constData(), &current) != 0
                || current.st_dev != info.st_dev || current.st_ino != info.st_ino)
                continue;
            sql("UPDATE entries SET bytes=?,mtime=?,ctime=? WHERE id=?",
                { next.totals.bytes, next.modified, next.changed, peer.id });
            if (!peer.scope) propagate(peer.parent, { next.totals.bytes - peer.totals.bytes, 0, 0, 0 });
        }
    }
    void move(const QString& source, const QString& destination)
    {
        const Node old = lookup(source);
        if (!old.id) {
            updatePath(destination);
            return;
        }
        struct stat st { };
        if (::lstat(QFile::encodeName(destination).constData(), &st) != 0 || old.device != device(st)
            || old.inode != inode(st)) {
            updatePath(source);
            updatePath(destination);
            return;
        }
        const Node parent = lookup(QFileInfo(destination).absolutePath());
        if (!parent.id || within(QFileInfo(destination).absolutePath(), source)) {
            updatePath(source);
            return;
        }
        const Node replaced = child(parent.id, QFileInfo(destination).fileName());
        if (replaced.id && replaced.id != old.id) {
            erase(replaced.id);
            propagate(parent.id, Totals { } - replaced.contribution());
        }
        sql("UPDATE entries SET parent=?,name=?,ctime=? WHERE id=?",
            { parent.id, QFileInfo(destination).fileName(), stamp(st.st_ctim), old.id });
        propagate(old.parent, Totals { } - old.contribution());
        propagate(parent.id, old.contribution());
    }
    // Bytes the stored total of a tree holds more than once: every name of
    // a file beyond the first one inside this tree. Stored totals add up all
    // names, which keeps every update a plain difference; what a tree shares
    // within itself depends on where one looks from (a name whose other name
    // lies outside the tree counts in full), so it is taken off here. Trees
    // without such names (most) cost nothing, and the answer is kept until
    // one of those names changes (see the 'linked-names' counter).
    qint64 shared(const QString& requested, const Node& n, bool fresh = false)
    {
        if (n.kind != 1 || n.totals.links < 2)
            return 0;
        linkedCounted = false; // names recorded after this answer count again
        auto counter = sql("SELECT value FROM cache_info WHERE key='linked-names'");
        const QString key = QString::number(n.id) + QLatin1Char(':')
            + (counter.next() ? counter.value(0).toString() : QString());
        counter.finish();
        if (!fresh) {
            auto kept = sql("SELECT shared FROM roots WHERE path=? AND shared_key=?", { requested, key });
            if (kept.next())
                return kept.value(0).toLongLong();
        }
        if (!sharedReady) {
            // Only directories that hold such names are entered, and only
            // those names are read. The join order and the index are stated:
            // left to itself SQLite walks every file of the database in
            // identity order, whatever the size of the tree asked about.
            sharedBytes = prepared(
                "WITH RECURSIVE tree(id) AS (SELECT ? UNION ALL SELECT e.id FROM entries e JOIN tree t ON e.parent=t.id "
                "WHERE e.kind=1 AND e.links>0 AND e.scope=0) "
                "SELECT COALESCE(SUM(extra),0) FROM (SELECT SUM(f.bytes)-MAX(f.bytes) AS extra FROM tree t "
                "CROSS JOIN entries f INDEXED BY link_parent ON f.parent=t.id "
                "WHERE f.kind=2 AND f.links>0 AND f.scope=0 "
                "GROUP BY f.device,f.inode HAVING COUNT(*)>1)");
            sharedReady = true;
        }
        exec(sharedBytes, { n.id });
        const qint64 extra = sharedBytes.next() ? sharedBytes.value(0).toLongLong() : 0;
        sharedBytes.finish();
        if (!readOnly)
            sql("UPDATE roots SET shared=?,shared_key=? WHERE path=?", { extra, key, requested });
        return extra;
    }
    DirectorySizeSnapshot snapshot(const QString& requested)
    {
        DirectorySizeSnapshot s;
        s.path = requested;
        s.canonicalPath = canonical.value(requested, requested);
        // Entries exist for every indexed descendant, even if that directory
        // has never owned a footer/root record before this process restart.
        const Node n = lookup(canonical.value(requested, requested));
        if (!n.id) {
            s.state = "unavailable";
            s.error = "Location is unavailable.";
            return s;
        }
        if (n.scope == 2) {
            s.state = "excluded";
            s.error = "Virtual filesystems are excluded from size accounting.";
            return s;
        }
        // An ancestor created while indexing a child is a lower bound, not a
        // completed cached total for the entire ancestor (notably "/").
        s.available = n.known;
        s.totals.bytes = n.totals.bytes - shared(requested, n, work.verify.contains(requested));
        s.totals.files = int(n.totals.files);
        s.totals.folders = int(n.totals.folders);
        s.canonicalPath = canonical.value(requested, requested);
        s.complete = n.known && n.totals.unknowns == 0;
        s.state = verifiedNow(n) && s.complete ? "ready" : "cached";
        if (work.cachedRoots.contains(requested) && !work.verify.contains(requested)) s.state = "cached";
        const auto filesystem = QStorageInfo(s.canonicalPath).fileSystemType();
        if (filesystem.startsWith("nfs") || filesystem == "cifs" || filesystem == "smbfs"
            || filesystem.startsWith("fuse"))
            s.state = "cached";
        int monitored = 0;
        {
            QMutexLocker lock(&work.watches->mutex);
            for (const auto& path : work.watches->names)
                if (within(path, s.canonicalPath))
                    ++monitored;
        }
        const auto expectedMonitors = n.totals.folders + 1 - (within(ownDirectory, s.canonicalPath) ? 1 : 0);
        if (monitored < expectedMonitors)
            s.state = "cached";
        if (!accessibleRoot(s.canonicalPath, n)) {
            s.complete = false;
            s.state = "unavailable";
            s.error = "Location is unavailable or its mounted filesystem changed.";
        } else if (::access(QFile::encodeName(s.canonicalPath).constData(), R_OK | X_OK) != 0) {
            // admin:///root is sized as the local /root, which this
            // (unprivileged) process cannot list. That is a final answer, not
            // a partial scan to retry: "cached" without totals kept the
            // footer at an animated "…" and every request rescanned it.
            s.complete = false;
            s.state = "denied";
            s.error = "Permission denied.";
        } else if (!s.complete)
            s.error = "Some directory contents could not be read.";
        s.checkedAt = QDateTime::currentDateTimeUtc();
        auto children
            = sql("SELECT name,kind,CASE WHEN scope=2 THEN 0 ELSE bytes END,"
                  "CASE WHEN scope=2 THEN 0 ELSE files END,CASE WHEN scope=2 THEN 0 ELSE folders END,"
                  "CASE WHEN scope=2 OR kind<>1 THEN 0 ELSE links END "
                  "FROM entries WHERE parent=? ORDER BY id LIMIT 512",
                { n.id });
        int childBudget = 64 * 1024;
        while (children.next()) {
            const auto childPath = QDir(requested).filePath(children.value(0).toString());
            childBudget -= childPath.size() * 2 + 2048;
            if (childBudget < 0) break;
            s.totals.children.insert(childPath,
                // "shared": the folder holds several names of one file, so its
                // bytes here (every name) exceed what it occupies.
                QVariantMap { { "directory", children.value(1).toInt() == 1 }, { "bytes", children.value(2) },
                    { "files", children.value(3) }, { "shared", children.value(5).toLongLong() > 1 },
                    { "folders",
                        children.value(4).toLongLong() + (children.value(1).toInt() == 1 ? 1 : 0) } });
        }
        return s;
    }
    // Device numbers of FUSE (ntfs-3g, sshfs), CIFS/NFS and re-enumerated USB
    // disks change on every (auto)mount, although the volume and its records
    // are the same. Every cached directory below such a volume then failed the
    // identity check and the next visit erased and rescanned the whole volume.
    // Rebinding is a database update only; the volume root's own inode must
    // still match, and a changed root timestamp still triggers the ordinary
    // incremental reconciliation (only changed directories are listed).
    void rebindVolume(const QString& path)
    {
        QString volume;
        for (const auto& boundary : mountBoundaries)
            if (boundary.size() > volume.size() && within(path, boundary))
                volume = boundary;
        if (volume.isEmpty() || scopeFor(volume) == 2)
            return;
        const Node n = lookup(volume);
        if (!n.id || n.kind != 1 || n.device.isEmpty())
            return;
        const auto native = QFile::encodeName(volume);
        struct stat st { };
        if (::stat(native.constData(), &st) != 0 || !S_ISDIR(st.st_mode) || n.device == device(st))
            return;
        struct statfs fs { };
        constexpr long autofsMagic = 0x0187; // an unmounted automount placeholder
        if (::statfs(native.constData(), &fs) != 0 || long(fs.f_type) == autofsMagic || n.inode != inode(st))
            return;
        sql("WITH RECURSIVE volume(id) AS (SELECT ? UNION ALL SELECT e.id FROM entries e "
            "JOIN volume v ON e.parent=v.id WHERE e.scope=0) "
            "UPDATE entries SET device=? WHERE device=? AND id IN (SELECT id FROM volume)",
            { n.id, device(st), n.device });
        if (n.known && (n.modified != stamp(st.st_mtim) || n.changed != stamp(st.st_ctim)))
            scan(volume, false);
    }
    // A dirty directory (collapsed hints, lost events) may hide in-place file
    // size changes that never touch the directory's own timestamps. A single
    // non-recursive listing reconciles its direct entries and descends only
    // into children whose identity or timestamps changed.
    void reconcileDirty(const QString& path)
    {
        if (scopeFor(path) == 2 || mountBoundaries.contains(path)) {
            updatePath(path);
            return;
        }
        const Node n = lookup(path);
        struct stat st { };
        if (n.id && n.kind == 1 && n.known && !n.scope
            && ::lstat(QFile::encodeName(path).constData(), &st) == 0 && S_ISDIR(st.st_mode)
            && n.device == device(st) && n.inode == inode(st))
            scan(path, false);
        else
            updatePath(path);
    }
    DirectorySizeWorkResult run()
    {
        initialize();
        for (const auto& path : work.requested) {
            const auto actual = QFileInfo(path).canonicalFilePath();
            rebindVolume(actual.isEmpty() ? path : actual);
        }
        QStringList dirty;
        auto rows = sql("SELECT path FROM dirty_paths WHERE ?=0 ORDER BY length(path),path",
            {work.backgroundWarmup ? 1 : 0});
        while (rows.next()) {
            const auto path = rows.value(0).toString();
            for (const auto& requested : work.requested) {
                if (within(path, requested) || within(requested, path)) {
                    dirty.push_back(path);
                    break;
                }
            }
        }
        rows.finish();
        for (const auto& path : dirty) {
            checkpoint();
            bool insideDemand = false;
            for (const auto& requested : work.requested)
                insideDemand = insideDemand || within(path, requested);
            if (insideDemand) {
                reconcileDirty(path);
                sql("DELETE FROM dirty_paths WHERE path=?", {path});
            } else {
                // An ancestor hint must not enumerate siblings of the visible
                // directory. Leave it pending for the ancestor's own reader.
                for (const auto& requested : work.requested)
                    if (within(requested, path)) updatePath(requested);
            }
        }
        QStringList scanned;
        for (const auto& path : work.requested) {
            work.progress->activeRequest.store(work.requestIds.value(path), std::memory_order_relaxed);
            QString actual = QFileInfo(path).canonicalFilePath();
            if (actual.isEmpty())
                actual = path;
            canonical[path] = actual;
            Node root = lookup(actual);
            if (!root.id)
                root = ensureDirectory(actual);
            if (!root.id)
                continue;
            if (root.scope == 2)
                continue;
            if (!accessibleRoot(actual, root))
                continue;
            if (root.known && work.peek.contains(path)) {
                struct stat info {};
                if (::lstat(QFile::encodeName(actual).constData(), &info) == 0
                    && (root.device != device(info) || root.inode != inode(info)
                        || root.modified != stamp(info.st_mtim) || root.changed != stamp(info.st_ctim)))
                    result.changedDirectories.push_back(actual);
            }
            sql("INSERT INTO roots(path,node,mount) VALUES(?,?,?) ON CONFLICT(path) DO UPDATE SET "
                "node=excluded.node",
                { path, root.id, QStorageInfo(actual).rootPath() });
            const bool force = !work.backgroundWarmup && (work.verify.contains(path) || needsVerification(path));
            const bool needsScan = !root.known || force;
            const bool reconcile = !needsScan && !work.backgroundWarmup && work.reconcile.contains(path);
            auto watched = sql("SELECT watch_session FROM roots WHERE path=?", { path });
            const bool needsWatches = !watched.next() || watched.value(0).toString() != work.session;
            watched.finish();
            const bool covered = std::any_of(scanned.cbegin(), scanned.cend(), [&](const auto& parent) {
                return within(actual, parent);
            });
            if ((needsScan || needsWatches || reconcile) && work.peek.contains(path)) {
                result.recheck.push_back(path);
                if (force) result.verifyAgain.push_back(path);
            }
            else if (reconcile) {
                // A cached total is trusted only as far as the last look at
                // its tree. Small trees are checked file by file; large ones
                // by their directories, which costs one stat per folder.
                const auto started = wallTime();
                if (!covered) {
                    if (root.totals.files <= work.exactFiles) verifyTree(actual, Verify::Files);
                    else compareDirectories(actual);
                    scanned.push_back(actual);
                }
                result.reconciled.insert(path, wallTime() - started);
                if (needsWatches)
                    sql("UPDATE roots SET watch_session=? WHERE path=?", { work.session, path });
            }
            else if (needsScan && !covered) {
                // An incomplete root (e.g. a scan interrupted by navigation)
                // only needs its missing parts: unchanged complete subtrees from
                // earlier sessions are reused. Forced verification stats all.
                reuseCached = !force;
                maintenance = work.backgroundWarmup || (force && !work.verify.contains(path));
                const auto started = wallTime();
                if (root.known) verifyTree(actual, work.verify.contains(path) ? Verify::Files : Verify::Resume);
                else scan(actual, true);
                reuseCached = true;
                maintenance = false;
                scanned.push_back(actual);
                // A fresh scan or full verification is a comparison as well.
                if (work.reconcile.contains(path))
                    result.reconciled.insert(path, wallTime() - started);
                if (work.backgroundWarmup) {
                    // Reusing a cached subtree is not a full validation of it.
                    // Keep lost-event invalidations for a later visible reader.
                    sql("UPDATE roots SET watch_session=? WHERE path=?", {work.session, path});
                } else {
                    sql("UPDATE roots SET needs_verify=0,watch_session=? WHERE path=? OR substr(path,1,?)=?",
                        { work.session, path, path == "/" ? 1 : path.size() + 1, path == "/" ? path : path + '/' });
                }
            }
            else if (needsWatches && !work.peek.contains(path)) {
                // A cached lookup never enumerates or watches descendants.
                sql("UPDATE roots SET watch_session=? WHERE path=?", { work.session, path });
            }
        }
        work.progress->activeRequest.store(0, std::memory_order_relaxed);
        const auto actualHint = [&](const QString& path) {
            QString mapped = path;
            int longest = -1;
            for (auto it = canonical.cbegin(); it != canonical.cend(); ++it)
                if (it.key().size() > longest && within(path, it.key())) {
                    mapped = it.value() + path.mid(it.key().size());
                    longest = it.key().size();
                }
            return mapped;
        };
        for (const auto& pair : work.moves) {
            checkpoint();
            move(actualHint(pair.first), actualHint(pair.second));
        }
        for (const auto& path : work.paths) {
            checkpoint();
            updatePath(actualHint(path));
        }
        for (const auto& path : work.directories) {
            checkpoint();
            const auto actual = actualHint(path);
            if (scopeFor(actual) != 2 && lookup(actual).id)
                scan(actual, false);
        }
        for (auto request = work.selections.cbegin(); request != work.selections.cend(); ++request) {
            auto paths = request.value();
            for (auto& path : paths)
                path = actualHint(path);
            std::sort(
                paths.begin(), paths.end(), [](const auto& a, const auto& b) { return a.size() < b.size(); });
            QSet<QString> selectedDirectories;
            DirectorySizeSnapshot selected;
            selected.available = selected.complete = true;
            selected.state = "ready";
            for (const auto& path : paths) {
                checkpoint();
                auto parentPath = QFileInfo(path).absolutePath();
                bool covered = false;
                for (auto ancestor = parentPath;; ancestor = QFileInfo(ancestor).absolutePath()) {
                    if (selectedDirectories.contains(ancestor)) {
                        covered = true;
                        break;
                    }
                    if (ancestor == "/")
                        break;
                }
                if (covered)
                    continue;
                struct stat info { };
                if (::lstat(QFile::encodeName(path).constData(), &info) != 0) {
                    selected.complete = false;
                    selected.state = "unavailable";
                    selected.error = "A selected item is unavailable.";
                    continue;
                }
                Node n;
                if (S_ISREG(info.st_mode) && within(path, ownDirectory)) {
                    selectedOwnFiles[request.key()].push_back(path);
                    continue;
                }
                if (S_ISDIR(info.st_mode)) {
                    n = ensureDirectory(path);
                    if (!n.id) {
                        selected.complete = false;
                        continue;
                    }
                    if (n.scope == 2) {
                        selected.complete = false;
                        selected.state = "excluded";
                        continue;
                    }
                    const bool forced = needsVerification(path);
                    if (!n.known || forced) {
                        reuseCached = !forced;
                        verifyTree(path);
                        reuseCached = true;
                    }
                    else if (!verifiedNow(n))
                        selected.state = "cached";
                    n = lookup(path);
                    selectedDirectories.insert(path);
                } else if (S_ISREG(info.st_mode)) {
                    const auto parent = ensureDirectory(parentPath);
                    if (!parent.id) {
                        selected.complete = false;
                        continue;
                    }
                    const auto old = child(parent.id, QFileInfo(path).fileName());
                    filesystemOf(info.st_dev, -1, parentPath);
                    n = upsert(parent.id, QFileInfo(path).fileName(), info, false, &old);
                    propagate(parent.id, n.contribution() - old.contribution());
                    updatePeers(n, info);
                    ++result.fileStats;
                } else {
                    selected.totals.bytes += blocks(info); // a link or special file: its own blocks, usually none
                    continue;
                }
                const auto amount = n.contribution(false);
                // Each selected folder counts a file once; a file shared by two
                // selected items still counts in both.
                selected.totals.bytes += amount.bytes - shared(path, n);
                selected.totals.files += int(amount.files);
                selected.totals.folders += int(amount.folders);
                if (amount.unknowns) {
                    selected.complete = false;
                    selected.state = "cached";
                }
            }
            selected.checkedAt = QDateTime::currentDateTimeUtc();
            result.selections.insert(request.key(), selected);
            selectionDirectories[request.key()] = selectedDirectories;
        }
        if (work.cancelled->load())
            throw std::runtime_error("Cancelled");
        if (!db.commit())
            fail(db.lastError().text());
        for (const auto& path : work.requested)
            result.snapshots.insert(path, snapshot(path));
        closeQueries();
        accountOwnFiles();
        return result;
    }
    DirectorySizeWorkResult peek()
    {
        initialize(true);
        if (!db.transaction())
            fail(db.lastError().text());
        for (const auto& path : work.requested) {
            const auto actual = QFileInfo(path).canonicalFilePath();
            canonical[path] = actual.isEmpty() ? path : actual;
            result.snapshots.insert(path, snapshot(path));
        }
        db.commit();
        closeQueries();
        accountOwnFiles();
        return result;
    }
    void closeQueries()
    {
        byId = QSqlQuery(); byName = QSqlQuery(); insert = QSqlQuery(); update = QSqlQuery();
        childTotals = QSqlQuery(); saveTotals = QSqlQuery(); anyChild = QSqlQuery();
        childBatch = QSqlQuery(); directoryBatch = QSqlQuery();
        unflaggedNames = QSqlQuery(); sharedBytes = QSqlQuery(); sharedReady = false;
        bulkInserts.clear();
        linkedBulkInserts.clear();
        db.close();
    }
    void accountOwnFiles()
    {
        // Index files are not recursively indexed: accounting for their actual
        // size at publication avoids an index-write -> size-change feedback loop.
        const auto artifacts
            = QDir(ownDirectory).entryInfoList(QDir::Files | QDir::Hidden | QDir::NoDotAndDotDot);
        qint64 ownBytes = 0;
        int ownFiles = 0;
        const auto onDisk = [](const QString& path) {
            struct stat info { };
            return ::lstat(QFile::encodeName(path).constData(), &info) == 0 ? qint64(directorySizeDiskBytes(info)) : 0;
        };
        for (const auto& file : artifacts) {
            ownBytes += onDisk(file.absoluteFilePath());
            ++ownFiles;
        }
        for (auto it = result.snapshots.begin(); it != result.snapshots.end(); ++it) {
            if (it->state == "excluded" || !within(ownDirectory, it->canonicalPath)
                || crossesMount(it->canonicalPath, ownDirectory))
                continue;
            it->totals.bytes += ownBytes;
            it->totals.files += ownFiles;
            for (auto child = it->totals.children.begin(); child != it->totals.children.end(); ++child) {
                const auto actualChild = QDir(it->canonicalPath).filePath(QFileInfo(child.key()).fileName());
                if (!within(ownDirectory, actualChild))
                    continue;
                auto values = child->toMap();
                values["bytes"] = values.value("bytes").toLongLong() + ownBytes;
                values["files"] = values.value("files").toInt() + ownFiles;
                *child = values;
            }
        }
        for (auto it = result.selections.begin(); it != result.selections.end(); ++it) {
            bool includesCache = false;
            for (const auto& root : selectionDirectories.value(it.key()))
                includesCache = includesCache || (within(ownDirectory, root) && !crossesMount(root, ownDirectory));
            if (includesCache) {
                it->totals.bytes += ownBytes;
                it->totals.files += ownFiles;
            } else
                for (const auto& path : selectedOwnFiles.value(it.key())) {
                    const QFileInfo file(path);
                    if (file.exists()) {
                        it->totals.bytes += onDisk(path);
                        ++it->totals.files;
                    }
                }
        }
    }
    bool crossesMount(const QString& root, const QString& path) const
    {
        for (const auto& boundary : mountBoundaries)
            if (boundary != root && within(boundary, root) && within(path, boundary)) return true;
        return false;
    }
    DirectorySizeWork work;
    DirectorySizeWorkResult result;
    QString connection, ownDirectory, epoch;
    QSqlDatabase db;
    QSqlQuery byId, byName, insert, update;
    QSqlQuery childTotals, saveTotals, anyChild, childBatch, directoryBatch;
    QSqlQuery unflaggedNames, sharedBytes;
    std::set<std::pair<dev_t, ino_t>> lookedUpNames;
    bool linkedCounted = false;
    bool sharedReady = false, readOnly = false;
    // Per device: whether its filesystem reports allocated blocks.
    std::map<dev_t, bool> reportsBlocks;
    dev_t lastDevice = 0;
    bool deviceKnown = false, trustZeroBlocks = true;
    static constexpr int kLeafColumns = 13;
    std::map<int, QSqlQuery> bulkInserts, linkedBulkInserts;
    // At most 64 rows each; no per-tree metadata retained in memory.
    QVariantList pendingLeaves, pendingLinkedLeaves;
    QHash<QString, QString> canonical;
    QSet<QString> mountBoundaries;
    QSet<QString> virtualRoots;
    QHash<quint64, QSet<QString>> selectionDirectories;
    QHash<quint64, QStringList> selectedOwnFiles;
    // Trust unchanged, completely indexed child directories from earlier
    // sessions (identity, mtime and ctime match). Explicit verification
    // (Refresh, lost events) leaves this off and stats every file instead.
    bool reuseCached = true;
    static constexpr int kDirectoryBatch = 64;
    QString verificationEpoch;
    // The unattended startup fill of "/" runs at roughly an eighth of one
    // core, other work nobody is looking at (re-verification after lost
    // events) at about a quarter, a newly opened folder at about half and an
    // open Properties dialog at full speed.
    bool maintenance = false;
    qint64 budget = 0;
    int batch = 0;
};
}

DirectorySizeWorkResult runDirectorySizeWork(const DirectorySizeWork& work)
{
    try {
        Store store(work);
        return store.run();
    } catch (const std::exception& error) {
        DirectorySizeWorkResult result;
        result.error = QString::fromUtf8(error.what());
        // This file contains reconstructible metadata only. Keep a corrupt copy
        // for diagnosis and rebuild, without removing any user file or total.
        if (result.error.contains("not a database", Qt::CaseInsensitive)
            || result.error.contains("malformed", Qt::CaseInsensitive)) {
            const auto backup = work.databasePath + ".corrupt-" + QUuid::createUuid().toString(QUuid::Id128);
            if (QFile::rename(work.databasePath, backup)) {
                try {
                    Store replacement(work);
                    return replacement.run();
                } catch (const std::exception& retry) {
                    result.error = QString::fromUtf8(retry.what());
                }
            }
        }
        return result;
    }
}

DirectorySizeWorkResult readDirectorySizeSnapshots(const DirectorySizeWork& work)
{
    if (!QFileInfo::exists(work.databasePath))
        return { };
    try {
        Store store(work);
        return store.peek();
    } catch (const std::exception& error) {
        DirectorySizeWorkResult result;
        result.error = QString::fromUtf8(error.what());
        return result;
    }
}
