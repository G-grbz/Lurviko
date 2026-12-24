#include "diskusagescan.h"
#include "directorysizeworker.h"
#include "filemetadata_p.h"

#include <QByteArray>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QThread>

#include <algorithm>
#include <array>
#include <cerrno>
#include <climits>
#include <condition_variable>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <mutex>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <system_error>
#include <thread>
#include <unistd.h>
#include <unordered_set>
#include <vector>

namespace {
constexpr int kOpenFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

// Folders are opened by path, so no descriptor stays open while its
// subfolders wait. Paths beyond PATH_MAX are walked in pieces.
int openDirectory(const QByteArray &path)
{
    const int direct = ::open(path.constData(), kOpenFlags);
    if (direct >= 0 || errno != ENAMETOOLONG)
        return direct;
    int current = ::open("/", O_PATH | O_DIRECTORY | O_CLOEXEC);
    qsizetype offset = 1;
    while (current >= 0 && offset < path.size()) {
        qsizetype end = path.size();
        if (end - offset > 3000) {
            end = path.lastIndexOf('/', offset + 3000);
            if (end <= offset) {
                ::close(current);
                errno = ENAMETOOLONG;
                return -1;
            }
        }
        const bool last = end == path.size();
        const int next = ::openat(current, path.mid(offset, end - offset).constData(),
            last ? kOpenFlags : O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        const int error = errno;
        ::close(current);
        errno = error;
        current = next;
        offset = end + 1;
    }
    return current;
}

bool within(const QString &path, const QString &root)
{
    return path == root || path.startsWith(root == QLatin1String("/") ? root : root + QLatin1Char('/'));
}

class Scan {
public:
    std::shared_ptr<std::atomic_bool> cancelled;
    std::shared_ptr<DirectorySizeProgress> progress;
    QSet<QByteArray> boundaries; // only those below a scanned folder; usually none
    std::vector<QByteArray> queue;
    std::atomic_bool incomplete { false };

    // False when the file was already counted under another name.
    bool firstName(const struct stat &info)
    {
        auto &shard = m_names[size_t(info.st_ino) % m_names.size()];
        const std::lock_guard<std::mutex> lock(shard.mutex);
        return shard.seen.insert({ info.st_dev, info.st_ino }).second;
    }

    void run(int threads)
    {
        m_threads = threads;
        std::vector<std::thread> workers;
        workers.reserve(size_t(threads - 1));
        for (int i = 1; i < threads; ++i) {
            try {
                workers.emplace_back([this] { work(); });
            } catch (const std::system_error &) {
                // Thread limit reached: the ones that did start do the work.
                const std::lock_guard<std::mutex> lock(m_mutex);
                m_threads = int(workers.size()) + 1;
                break;
            }
        }
        work();
        for (auto &worker : workers)
            worker.join();
    }

private:
    struct Identity {
        dev_t device;
        ino_t inode;
        bool operator==(const Identity &other) const { return device == other.device && inode == other.inode; }
    };
    struct IdentityHash {
        size_t operator()(const Identity &id) const
        {
            return std::hash<quint64>()(quint64(id.inode) * 0x9E3779B97F4A7C15ULL ^ quint64(id.device));
        }
    };
    struct Shard {
        std::mutex mutex;
        std::unordered_set<Identity, IdentityHash> seen;
    };

    void work()
    {
        std::vector<QByteArray> local;
        while (true) {
            if (local.empty() && !take(local))
                return;
            const QByteArray path = std::move(local.back());
            local.pop_back();
            if (cancelled->load(std::memory_order_relaxed)) {
                local.clear();
                continue; // take() releases everybody
            }
            read(path, local);
            // The oldest entries are the highest folders, so a hand-over
            // usually carries a whole subtree and stays rare.
            if (local.size() > 1 && m_waiting.load(std::memory_order_relaxed) > 0) {
                const auto half = local.begin() + std::ptrdiff_t(local.size() / 2);
                {
                    const std::lock_guard<std::mutex> lock(m_mutex);
                    queue.insert(queue.end(), std::make_move_iterator(local.begin()), std::make_move_iterator(half));
                }
                local.erase(local.begin(), half);
                m_changed.notify_all();
            }
        }
    }
    // Blocks until there is work; false once every thread has run out of it.
    bool take(std::vector<QByteArray> &local)
    {
        std::unique_lock<std::mutex> lock(m_mutex);
        ++m_waiting;
        while (true) {
            if (cancelled->load(std::memory_order_relaxed))
                m_done = true;
            if (!m_done && !queue.empty()) {
                const size_t count = std::clamp<size_t>(queue.size() / size_t(m_threads), 1, 64);
                const auto from = queue.end() - std::ptrdiff_t(count);
                local.assign(std::make_move_iterator(from), std::make_move_iterator(queue.end()));
                queue.erase(from, queue.end());
                --m_waiting;
                return true;
            }
            if (m_waiting.load() >= m_threads)
                m_done = true;
            if (m_done) {
                m_changed.notify_all();
                return false;
            }
            m_changed.wait(lock);
        }
    }
    void read(const QByteArray &path, std::vector<QByteArray> &subfolders)
    {
        qint64 bytes = 0;
        int files = 0, folders = 0;
        const auto publish = [&] {
            progress->bytes.fetch_add(bytes, std::memory_order_relaxed);
            progress->files.fetch_add(files, std::memory_order_relaxed);
            progress->folders.fetch_add(folders, std::memory_order_relaxed);
            bytes = 0;
            files = folders = 0;
        };
        const int descriptor = openDirectory(path);
        struct stat info { };
        if (descriptor < 0) {
            if (errno == ENOENT || errno == ENOTDIR || errno == ELOOP)
                return; // removed or replaced since its parent was read
            incomplete.store(true, std::memory_order_relaxed);
            // The folder's own blocks are visible even if its contents are not.
            if (directoryMetadataAt(AT_FDCWD, path.constData(), &info, true) == 0)
                bytes = qint64(info.st_blocks) * 512;
            publish();
            return;
        }
        bool trustZeroBlocks = true;
        if (::fstat(descriptor, &info) == 0) {
            bytes = qint64(info.st_blocks) * 512;
            struct statfs filesystem { };
            trustZeroBlocks = ::fstatfs(descriptor, &filesystem) != 0
                || directorySizeReportsBlocks(long(filesystem.f_type));
        }
        DIR *directory = ::fdopendir(descriptor);
        if (!directory) {
            ::close(descriptor);
            incomplete.store(true, std::memory_order_relaxed);
            publish();
            return;
        }
        int batch = 0;
        while (true) {
            errno = 0;
            const dirent *entry = ::readdir(directory);
            if (!entry) {
                if (errno != 0)
                    incomplete.store(true, std::memory_order_relaxed);
                break;
            }
            if (!std::strcmp(entry->d_name, ".") || !std::strcmp(entry->d_name, ".."))
                continue;
            if (++batch >= 512) {
                batch = 0;
                publish();
                if (cancelled->load(std::memory_order_relaxed))
                    break;
            }
            QByteArray child;
            const auto childPath = [&] {
                child.reserve(path.size() + 1 + qsizetype(std::strlen(entry->d_name)));
                child.append(path);
                if (!child.endsWith('/'))
                    child.append('/');
                child.append(entry->d_name);
            };
            // Mount points are skipped by name, so no other disk is touched.
            if (!boundaries.isEmpty()) {
                childPath();
                if (boundaries.contains(child))
                    continue;
            }
            // Folders are measured when they are opened.
            bool folder = entry->d_type == DT_DIR;
            if (!folder) {
                if (directoryMetadataAt(descriptor, entry->d_name, &info, true) != 0) {
                    if (errno != ENOENT)
                        incomplete.store(true, std::memory_order_relaxed);
                    continue;
                }
                folder = S_ISDIR(info.st_mode); // filesystems without d_type
            }
            if (folder) {
                if (child.isEmpty())
                    childPath();
                ++folders;
                subfolders.push_back(std::move(child));
                continue;
            }
            if (S_ISREG(info.st_mode)) {
                ++files;
                const qint64 occupied = directorySizeDiskBytes(info, trustZeroBlocks);
                if (occupied > 0 && (info.st_nlink < 2 || firstName(info)))
                    bytes += occupied;
            } else {
                bytes += qint64(info.st_blocks) * 512; // link or special file
            }
        }
        ::closedir(directory);
        publish();
    }

    std::mutex m_mutex;
    std::condition_variable m_changed;
    std::atomic_int m_waiting { 0 };
    int m_threads = 1;
    bool m_done = false;
    std::array<Shard, 16> m_names;
};
}

DiskUsage scanDiskUsage(const QStringList &roots, const QSet<QString> &boundaries,
    const std::shared_ptr<std::atomic_bool> &cancelled,
    const std::shared_ptr<DirectorySizeProgress> &progress, int threads)
{
    DiskUsage usage;
    Scan scan;
    scan.cancelled = cancelled;
    scan.progress = progress;
    // Shorter paths first, so a selected folder covers its selected contents.
    QStringList ordered = roots;
    std::sort(ordered.begin(), ordered.end(), [](const QString &a, const QString &b) {
        return a.size() == b.size() ? a < b : a.size() < b.size();
    });
    QSet<QString> folders;
    const auto virtualFolder = [&boundaries](const QString &path) {
        // Removable drives are real filesystems mounted below /run/media.
        const QString media = QStringLiteral("/run/media");
        if (within(path, media))
            for (const auto &mount : boundaries)
                if (mount != media && within(mount, media) && within(path, mount))
                    return false;
        for (const char *root : { "/proc", "/sys", "/dev", "/run" })
            if (within(path, QLatin1String(root)))
                return true;
        return false;
    };
    for (const auto &requested : std::as_const(ordered)) {
        if (cancelled->load(std::memory_order_relaxed))
            break;
        // The item itself may not be followed if it is a link, but the way to
        // it may lead through links; mount points are known by real path only.
        const QFileInfo item(QDir::cleanPath(requested));
        const QString parent = QFileInfo(item.absolutePath()).canonicalFilePath();
        const QString path = item.fileName().isEmpty() ? QStringLiteral("/")
            : parent.isEmpty() ? item.absoluteFilePath() : QDir(parent).filePath(item.fileName());
        bool covered = folders.contains(path);
        for (QString up = QFileInfo(path).absolutePath(); !covered; up = QFileInfo(up).absolutePath()) {
            covered = folders.contains(up);
            if (up == QLatin1String("/") || up.isEmpty())
                break;
        }
        if (covered)
            continue;
        const QByteArray native = QFile::encodeName(path);
        struct stat info { };
        if (directoryMetadataAt(AT_FDCWD, native.constData(), &info, true) != 0) {
            usage.complete = false;
            usage.state = errno == EACCES ? QStringLiteral("denied") : QStringLiteral("unavailable");
            continue;
        }
        if (S_ISDIR(info.st_mode)) {
            if (virtualFolder(path)) {
                usage.complete = false;
                usage.state = QStringLiteral("excluded");
                continue;
            }
            if (::access(native.constData(), R_OK | X_OK) != 0) {
                usage.complete = false;
                usage.state = QStringLiteral("denied");
                continue;
            }
            folders.insert(path);
            ++usage.rootFolders;
            scan.queue.push_back(native);
            for (const auto &mount : boundaries)
                if (mount != path && within(mount, path))
                    scan.boundaries.insert(QFile::encodeName(mount));
        } else if (S_ISREG(info.st_mode)) {
            struct statfs filesystem { };
            const bool trust = ::statfs(QFile::encodeName(QFileInfo(path).absolutePath()).constData(), &filesystem) != 0
                || directorySizeReportsBlocks(long(filesystem.f_type));
            progress->files.fetch_add(1, std::memory_order_relaxed);
            if (info.st_nlink < 2 || scan.firstName(info))
                progress->bytes.fetch_add(directorySizeDiskBytes(info, trust), std::memory_order_relaxed);
        } else {
            progress->bytes.fetch_add(qint64(info.st_blocks) * 512, std::memory_order_relaxed);
        }
    }
    if (!scan.queue.empty()) {
        // Waiting for the disk dominates a first scan, so small machines
        // still use several threads; beyond 16 there is nothing left to gain.
        scan.run(threads > 0 ? threads : std::clamp(QThread::idealThreadCount(), 4, 16));
    }
    if (cancelled->load(std::memory_order_relaxed)) {
        usage.complete = false;
        usage.state = QStringLiteral("cancelled");
        return usage;
    }
    usage.bytes = progress->bytes.load();
    usage.files = progress->files.load();
    usage.folders = progress->folders.load();
    if (scan.incomplete.load())
        usage.complete = false;
    // Whatever could be read is a usable lower bound.
    if (!usage.complete && (usage.rootFolders > 0 || usage.files > 0))
        usage.state = QStringLiteral("cached");
    return usage;
}
