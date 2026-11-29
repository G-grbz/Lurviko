#pragma once
#include "directorysizeindex.h"
#include <QCoreApplication>
#include <QDeadlineTimer>
#include <QElapsedTimer>
#include <QHash>
#include <QObject>
#include <QFileSystemWatcher>
#include <QFileInfo>
#include <QMetaObject>
#include <QMutex>
#include <QStringList>
#include <QThread>

// Every native watch operation touches the path: QFileSystemWatcher::addPath
// stats it and inotify_add_watch resolves it. On an unreachable network share
// (CIFS/NFS, autofs) each of those calls blocks until the kernel gives up,
// which can take minutes. They therefore run on one shared worker thread and
// never on the GUI thread; a dead mount only delays live updates.
inline QThread* nativeDirectoryWatchThread()
{
    static QThread* thread = [] {
        auto* t = new QThread;
        t->setObjectName(QStringLiteral("DirectoryWatch"));
        t->start();
        // Never wait for it: it may be stuck on an unreachable mount.
        if (auto* app = QCoreApplication::instance())
            QObject::connect(app, &QCoreApplication::aboutToQuit, t, [t] { t->quit(); });
        return t;
    }();
    return thread;
}

class NativeDirectoryWatcher : public QObject {
    Q_OBJECT
public:
    NativeDirectoryWatcher() : m_watcher(new QFileSystemWatcher(this)) {
        connect(m_watcher, &QFileSystemWatcher::directoryChanged, this, [this](const QString& path) {
            emit directoryChanged(path);
            // QFileSystemWatcher can drop moved watches.
            if (m_wanted.contains(path) && !m_watcher->directories().contains(path) && QFileInfo(path).isDir())
                m_watcher->addPath(path);
            emit armed(m_watcher->directories());
        });
    }
    // Thread-safe. Requests arriving while the worker is blocked collapse
    // into a single pass over the latest path list.
    void request(const QStringList& paths) {
        QMutexLocker lock(&m_mutex);
        m_requested = paths;
        if (m_scheduled) return;
        m_scheduled = true;
        QMetaObject::invokeMethod(this, &NativeDirectoryWatcher::apply, Qt::QueuedConnection);
    }
signals:
    void directoryChanged(const QString& path);
    void armed(const QStringList& directories);
private:
    void apply() {
        {
            QMutexLocker lock(&m_mutex);
            m_wanted = m_requested;
            m_scheduled = false;
        }
        const QStringList old = m_watcher->directories();
        for (const auto& path : old)
            if (!m_wanted.contains(path)) m_watcher->removePath(path);
        for (const auto& path : std::as_const(m_wanted)) {
            if (m_watcher->directories().contains(path)) continue;
            const auto backoff = m_retryAfter.constFind(path);
            if (backoff != m_retryAfter.cend() && !backoff->hasExpired()) continue;
            QElapsedTimer probe;
            probe.start();
            if (QFileInfo(path).isDir()) {
                m_retryAfter.remove(path);
                m_watcher->addPath(path);
            } else if (probe.elapsed() > 1000) {
                // A slow failure means an unreachable mount: each retry would
                // hold this shared thread for the full kernel timeout again.
                m_retryAfter.insert(path, QDeadlineTimer(30000));
            }
        }
        for (auto it = m_retryAfter.begin(); it != m_retryAfter.end();)
            it = m_wanted.contains(it.key()) ? std::next(it) : m_retryAfter.erase(it);
        emit armed(m_watcher->directories());
    }
    QFileSystemWatcher* m_watcher;
    QStringList m_wanted;
    QHash<QString, QDeadlineTimer> m_retryAfter;
    QMutex m_mutex;
    QStringList m_requested;
    bool m_scheduled = false;
};

// Compatibility facade for DirectoryModel's existing refresh/metadata slots.
// No per-file native watches: the central directory watch supplies child events.
class DirectoryWatchSubscription : public QObject {
    Q_OBJECT
public:
    explicit DirectoryWatchSubscription(QObject* parent = nullptr)
        : QObject(parent), m_native(new NativeDirectoryWatcher) {
        auto* service = DirectorySizeIndex::instance();
        connect(service, &DirectorySizeIndex::directoryChanged, this, [this](const QString& path) {
            if (m_enabled && m_paths.contains(path)) emit directoryChanged(path);
        });
        connect(service, &DirectorySizeIndex::fileChanged, this, [this](const QString& directory, const QString& path) {
            if (m_enabled && m_paths.contains(directory)) emit fileChanged(path);
        });
        // Independent visible-directory notification path: size-index jobs can
        // be busy, cancelled or rearming their own inotify subscriptions while
        // an external process atomically publishes a new file. A single native
        // watch per visible directory keeps the listing live. Both signals
        // feed the model's existing coalesced refresh timer.
        m_native->moveToThread(nativeDirectoryWatchThread());
        connect(m_native, &NativeDirectoryWatcher::directoryChanged, this, [this](const QString& path) {
            if (m_enabled && m_paths.contains(path)) emit directoryChanged(path);
        });
        connect(m_native, &NativeDirectoryWatcher::armed, this, [this](const QStringList& directories) {
            m_nativeDirectories = directories;
        });
    }
    ~DirectoryWatchSubscription() override {
        if (auto* s = DirectorySizeIndex::existing()) s->setWatchedDirectories(this, {});
        m_native->deleteLater();
    }
    QStringList directories() const { return m_paths; }
    // Directories the native watcher has armed so far (updated asynchronously).
    QStringList nativeDirectories() const { return m_nativeDirectories; }
    QStringList files() const { return {}; }
    void addPath(const QString& path) { if (!m_paths.contains(path)) m_paths.append(path); update(); }
    void addPaths(const QStringList&) {} // old per-file registration is deliberately unnecessary
    void addFile(const QString&) {}
    void removePath(const QString& path) { m_paths.removeAll(path); update(); }
    void removePaths(const QStringList& paths) { for (const auto& p : paths) m_paths.removeAll(p); update(); }
    void setEnabled(bool enabled) { if (m_enabled != enabled) { m_enabled = enabled; update(); } }
    // A native watch can be dropped by a directory move/unmount or backend
    // resource pressure. Re-arm missing paths without touching active watches.
    void ensureNativeWatches() { if (m_enabled) requestNative(); }
signals:
    void directoryChanged(const QString& path);
    void fileChanged(const QString& path);
private:
    void update() {
        DirectorySizeIndex::instance()->setWatchedDirectories(this, m_enabled ? m_paths : QStringList());
        requestNative();
    }
    void requestNative() { m_native->request(m_enabled ? m_paths : QStringList()); }
    NativeDirectoryWatcher* m_native; // lives on the watch thread; deleted via deleteLater
    QStringList m_paths;
    QStringList m_nativeDirectories;
    bool m_enabled = true;
};
