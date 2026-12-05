#pragma once

#include <QObject>
#include <QVariantMap>
#include <QCache>
#include <QFileSystemWatcher>
#include <QTimer>

class MusicMetadataManager : public QObject
{
    Q_OBJECT
public:
    explicit MusicMetadataManager(QObject *parent = nullptr);

    Q_INVOKABLE QVariantMap load(const QString &url) const;
    Q_INVOKABLE void request(const QString &url);
    Q_INVOKABLE void clear();
    Q_INVOKABLE bool watchAudio(const QString &url);

signals:
    void metadataReady(const QString &url, const QVariantMap &metadata);
    void audioChanged();

private:
    static QString localPathForUrl(const QString &url);
    static QString readTextFile(const QString &path);
    static QVariantMap parseLyrics(const QString &text);
    static QVariantMap ffprobeMetadata(const QString &path);
    static QString fingerprint(const QString &url);
    bool refreshAudioIdentity();
    void startPending();
    QCache<QString, QVariantMap> m_cache{8192}; // KiB; bounded lyric cache.
    QString m_pendingUrl;
    quint64 m_generation = 0;
    bool m_workerActive = false;
    QFileSystemWatcher m_audioWatcher;
    QTimer m_audioChangeTimer;
    QString m_audioPath;
    QString m_audioIdentity;
};
