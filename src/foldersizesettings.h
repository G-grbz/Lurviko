#pragma once

#include <QObject>

// "Keep folder sizes up to date" (off by default), QML singleton FolderSizes.
//
// On: DirectorySizeIndex fills and maintains its database, and the status bar
// and the Home cards show folder sizes. Off: that service takes no work at
// all and Properties measures the chosen folder directly (scanDiskUsage()).
class FolderSizeSettings : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled WRITE setEnabled NOTIFY enabledChanged)
    // Disk space taken by the stored sizes, as of the last refreshCacheBytes().
    Q_PROPERTY(qint64 cacheBytes READ cacheBytes NOTIFY cacheBytesChanged)

public:
    static FolderSizeSettings *instance();

    bool enabled() const { return m_enabled; }
    Q_INVOKABLE void setEnabled(bool enabled);
    qint64 cacheBytes() const { return m_cacheBytes; }
    Q_INVOKABLE void refreshCacheBytes();
    // Deletes the stored sizes. While enabled they are then collected anew.
    Q_INVOKABLE void clearCache();

signals:
    void enabledChanged();
    void cacheBytesChanged();

private:
    FolderSizeSettings();
    bool m_enabled = false;
    qint64 m_cacheBytes = 0;
};
