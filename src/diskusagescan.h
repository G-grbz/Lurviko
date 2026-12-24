#pragma once

#include <QSet>
#include <QString>
#include <QStringList>
#include <atomic>
#include <memory>

struct DirectorySizeProgress;

// What a set of files and folders occupies on disk right now, counted like
// `du`: allocated blocks, folders included, a file with several names once.
struct DiskUsage {
    qint64 bytes = 0;
    int files = 0;
    int folders = 0; // below the given folders; those themselves are not counted
    int rootFolders = 0;
    bool complete = true;
    // "ready", "cached" (some contents could not be read), "denied",
    // "excluded" (virtual filesystem), "unavailable" or "cancelled"
    QString state = QStringLiteral("ready");
};

// Reads everything from disk once, with several threads, and keeps nothing:
// no database, no watches. Used by Properties while folder sizes are not
// tracked in the background. Blocks until finished; run it off the GUI thread.
// Folders in `boundaries` (mount points) belong to other volumes and are left
// out unless they are given as a root themselves.
DiskUsage scanDiskUsage(const QStringList &roots, const QSet<QString> &boundaries,
    const std::shared_ptr<std::atomic_bool> &cancelled,
    const std::shared_ptr<DirectorySizeProgress> &progress, int threads = 0);
