#include "filemetadata_p.h"
#include "directorysizeworker.h"

#include <QDir>
#include <QFile>
#include <QThread>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <time.h>
#include <unistd.h>
#include <cstring>
#include <set>
#include <utility>
#include <vector>

namespace {
qint64 threadCpuTime()
{
    timespec time{};
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time);
    return qint64(time.tv_sec) * 1000000000 + time.tv_nsec;
}
struct Child {
    QString path;
    qint64 bytes = 0;
    int files = 0, folders = 0;
    bool directory = false;
    // Holds a name of a file that has several: its blocks went to whichever
    // name was met first, so this subtotal cannot stand on its own.
    bool shared = false;
};
using Identity = std::pair<dev_t, ino_t>;
struct Frame {
    DIR *directory;
    int child;
    Identity identity;
    bool trustZeroBlocks; // see directorySizeReportsBlocks()
};
}

DirectorySizeResult scanDirectorySize(const QString &root,
    const std::shared_ptr<std::atomic_bool> &cancelled,
    const std::shared_ptr<std::atomic_int> &foregroundDemand,
    const std::shared_ptr<DirectorySizeProgress> &progress, bool background)
{
    DirectorySizeResult result;
    std::vector<Child> children;
    std::vector<Frame> stack;
    std::set<Identity> ancestors;
    // Sizes are bytes on disk, as `du` counts them: the allocated blocks of
    // files and of the directories themselves, and a file with several names
    // once. Only such files are remembered.
    std::set<Identity> counted;
    dev_t filesystem = 0;
    bool filesystemKnown = false, trustZeroBlocks = true;
    const auto push = [&](int descriptor, int child) {
        if (descriptor < 0) return;
        struct stat info{};
        if (::fstat(descriptor, &info) != 0 || !S_ISDIR(info.st_mode)
                || ancestors.count({info.st_dev, info.st_ino})) {
            ::close(descriptor);
            return;
        }
        if (!filesystemKnown || filesystem != info.st_dev) {
            struct statfs fs{};
            trustZeroBlocks = ::fstatfs(descriptor, &fs) != 0 || directorySizeReportsBlocks(long(fs.f_type));
            filesystem = info.st_dev;
            filesystemKnown = true;
        }
        const bool trust = trustZeroBlocks;
        DIR *directory = ::fdopendir(descriptor);
        if (!directory) { ::close(descriptor); return; }
        const qint64 own = qint64(info.st_blocks) * 512;
        result.bytes += own;
        if (child >= 0) children[child].bytes += own;
        const Identity identity{info.st_dev, info.st_ino};
        ancestors.insert(identity);
        stack.push_back({directory, child, identity, trust});
    };
    // The explicitly opened root may be an alias. Descendants are opened
    // relative to directory descriptors with O_NOFOLLOW, including replacements.
    push(::open(QFile::encodeName(root).constData(), O_RDONLY | O_DIRECTORY | O_CLOEXEC), -1);
    qint64 budgetStart = threadCpuTime();
    int batch = 0;
    while (!stack.empty() && !cancelled->load(std::memory_order_relaxed)) {
        const auto frame = stack.back();
        dirent *entry = ::readdir(frame.directory);
        if (!entry) {
            ::closedir(frame.directory);
            ancestors.erase(frame.identity);
            stack.pop_back();
            continue;
        }
        if (!std::strcmp(entry->d_name, ".") || !std::strcmp(entry->d_name, "..")) continue;
        int childIndex = frame.child;
        if (childIndex == -1) {
            if (!background || children.size() < 4096) {
                childIndex = int(children.size());
                children.push_back({QDir(root).filePath(QFile::decodeName(entry->d_name))});
            } else {
                childIndex = -2; // Total remains exact; omit excess cached subtotals.
            }
        }
        Child *child = childIndex >= 0 ? &children[childIndex] : nullptr;
        const int descriptor = ::dirfd(frame.directory);
        struct stat info{};
        // d_type saves the stat call for directories, which are measured when
        // opened. Everything else needs one non-following stat for its blocks:
        // a long symbolic link occupies a block as well.
        const bool haveInfo = entry->d_type != DT_DIR
            && directoryMetadataAt(descriptor, entry->d_name, &info, true) == 0;
        const bool directory = entry->d_type == DT_DIR || (haveInfo && S_ISDIR(info.st_mode));
        if (directory) {
            if (child && frame.child == -1) child->directory = true;
            ++result.folders;
            if (child) ++child->folders;
            push(::openat(descriptor, entry->d_name,
                O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW), childIndex);
        } else if (haveInfo && S_ISREG(info.st_mode)) {
            qint64 bytes = directorySizeDiskBytes(info, frame.trustZeroBlocks);
            if (info.st_nlink > 1 && bytes > 0) {
                if (child) child->shared = true;
                if (!counted.insert({info.st_dev, info.st_ino}).second)
                    bytes = 0; // another name of a file already counted
            }
            ++result.files; result.bytes += bytes;
            if (child) { ++child->files; child->bytes += bytes; }
        } else if (haveInfo) {
            const qint64 bytes = qint64(info.st_blocks) * 512; // link or special file
            result.bytes += bytes;
            if (child) child->bytes += bytes;
        }
        // Budget CPU time, not time spent waiting on storage. No QString,
        // QFileInfo, path normalization or map lookup is needed per descendant.
        if (background && ++batch >= 64) {
            batch = 0;
            const auto now = threadCpuTime();
            if (now - budgetStart >= 2000000) {
                progress->bytes.store(result.bytes, std::memory_order_relaxed);
                progress->files.store(result.files, std::memory_order_relaxed);
                progress->folders.store(result.folders, std::memory_order_relaxed);
                if (foregroundDemand->load(std::memory_order_relaxed) == 0)
                    QThread::msleep(18);
                budgetStart = threadCpuTime();
            }
        }
    }
    for (const auto &frame : stack) ::closedir(frame.directory);
    if (cancelled->load(std::memory_order_relaxed)) return {};
    for (const auto &child : children)
        result.children.insert(child.path, QVariantMap{{"bytes", child.bytes}, {"files", child.files},
            {"folders", child.folders}, {"directory", child.directory}, {"shared", child.shared}});
    return result;
}
