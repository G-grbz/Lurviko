#pragma once

#include "directorysizeworker.h"
#include <QObject>
#include <QDateTime>
#include <QVariantMap>
#include <QStringList>
#include <memory>

struct DirectorySizeSnapshot {
    QString path;
    QString canonicalPath;
    DirectorySizeResult totals;
    bool available = false;
    bool complete = false;
    bool calculating = false;
    QString state = QStringLiteral("missing");
    QString error;
    QDateTime checkedAt;
};

// One application-wide owner. Writes/scans are serial; cached reads have a
// separate bounded worker so navigation never waits behind a tree scan.
// Producers report filesystem hints, never arithmetic deltas or index membership.
class DirectorySizeIndex : public QObject {
    Q_OBJECT
public:
    explicit DirectorySizeIndex(
        const QString& databasePath = { }, QObject* parent = nullptr, int directoryWatchLimit = 256);
    ~DirectorySizeIndex() override;
    static DirectorySizeIndex* instance();
    static DirectorySizeIndex* existing();

    // While disabled no size work of any kind is accepted: no scans, no
    // database access, no remembered hints. Directory watches and their
    // directoryChanged/fileChanged signals keep serving the file lists.
    bool enabled() const;
    void setEnabled(bool enabled);
    // Caches of earlier formats are normally removed by the first scan;
    // without scans they would stay on the disk forever.
    void removeObsoleteCaches();
    // Bytes the stored sizes occupy, outdated formats and damaged copies included.
    qint64 cacheBytes() const;
    // Deletes them as soon as no worker has the database open. Only while
    // disabled; enabling again meanwhile waits until the files are gone.
    void clearCache();

    DirectorySizeSnapshot snapshot(const QString& path) const;
    bool request(const QString& path, bool forceVerification = false);
    // One initial background fill; persisted totals avoid another full scan at startup.
    void warmup(const QString& path = QStringLiteral("/"));
    void retain(QObject* consumer, const QString& path);
    void release(QObject* consumer);
    void setWatchedDirectories(QObject* owner, const QStringList& paths);
    void setIoBusy(QObject* producer, bool busy);
    void observePaths(const QStringList& paths);
    void observeOperation(const QStringList& paths, const QStringList& directories = {});
    void observeDirectory(const QString& path, bool forceReconciliation = false);
    void observeMove(const QString& source, const QString& destination);
    void verifyAll();
    void invalidateAllCached();
    // Compare the cached trees of the directories on screen with the disk
    // again (rate-limited); for moments such as the window regaining focus.
    void revalidateVisible();
    int activeWatchCount() const;
    quint64 inspectSelection(const QStringList& paths);
    void cancelSelection(quint64 request);
    bool busy() const;
    std::shared_ptr<std::atomic_int> foregroundDemand() const;

signals:
    void enabledChanged(bool enabled);
    void cacheCleared();
    void directoryChanged(const QString& path);
    void fileChanged(const QString& directory, const QString& path);
    void snapshotChanged(const QString& path);
    // Diagnostics also make it possible to test that updates do not rescan trees.
    void workCompleted(qint64 fileStats, qint64 directoryListings);
    void selectionReady(quint64 request, const DirectorySizeSnapshot& snapshot);

private:
    struct Private;
    std::unique_ptr<Private> d;
    void startPending();
    void startPeek();
    void startClearing();
    void recoverLostEvents();
    void updateWatches();
    void readEvents();
};
