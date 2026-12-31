#pragma once

#include <QAbstractListModel>
#include <QDateTime>
#include "directorywatchsubscription.h"
#include <QTimer>
#include <QSet>
#include <QStringList>
#include <QUrl>
#include <QVector>
#include <QVariantMap>
#include <QVariant>
#include <QNetworkAccessManager>
#include <QNetworkRequest>
#include <QPointer>
#include <QRegularExpression>
#include <QQueue>
#include <QHash>
#include <QSharedPointer>
#include <QMutex>
#include <QWaitCondition>
#include <KIO/ListJob>

#include <atomic>
#include <memory>

class ContentIndexModel;
class QProcess;

class DirectoryModel : public QAbstractListModel
{
    Q_OBJECT
    Q_PROPERTY(bool monitoringEnabled READ monitoringEnabled WRITE setMonitoringEnabled)
    Q_PROPERTY(bool gitEnabled READ gitEnabled WRITE setGitEnabled NOTIFY gitEnabledChanged)
    Q_PROPERTY(QString location READ location WRITE setLocation NOTIFY locationChanged)
    Q_PROPERTY(ContentIndexModel *contentIndexSource READ contentIndexSource WRITE setContentIndexSource NOTIFY contentIndexSourceChanged)
    Q_PROPERTY(QString parentLocation READ parentLocation NOTIFY locationChanged)
    Q_PROPERTY(QString displayLocation READ displayLocation NOTIFY locationChanged)
    Q_PROPERTY(bool remote READ remote NOTIFY locationChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(QString errorString READ errorString NOTIFY errorStringChanged)
    Q_PROPERTY(bool showHidden READ showHidden WRITE setShowHidden NOTIFY showHiddenChanged)
    Q_PROPERTY(QString hiddenPlacement READ hiddenPlacement WRITE setHiddenPlacement NOTIFY hiddenPlacementChanged)
    Q_PROPERTY(QString sortMode READ sortMode WRITE setSortMode NOTIFY sortModeChanged)
    Q_PROPERTY(bool sortAscending READ sortAscending WRITE setSortAscending NOTIFY sortAscendingChanged)
    Q_PROPERTY(QString googleAccessToken READ googleAccessToken WRITE setGoogleAccessToken NOTIFY googleAccessTokenChanged)
    Q_PROPERTY(QString oneDriveAccessToken READ oneDriveAccessToken WRITE setOneDriveAccessToken NOTIFY oneDriveAccessTokenChanged)
    Q_PROPERTY(bool searchActive READ searchActive NOTIFY searchChanged)
    Q_PROPERTY(QString searchQuery READ searchQuery NOTIFY searchChanged)
    Q_PROPERTY(bool searchEverywhere READ searchEverywhere NOTIFY searchChanged)
    Q_PROPERTY(QString searchSessionId READ searchSessionId NOTIFY searchChanged)
    Q_PROPERTY(qint64 storageTotalBytes READ storageTotalBytes NOTIFY storageInfoChanged)
    Q_PROPERTY(qint64 storageAvailableBytes READ storageAvailableBytes NOTIFY storageInfoChanged)
    Q_PROPERTY(bool heavyIoBusy READ heavyIoBusy WRITE setHeavyIoBusy NOTIFY heavyIoBusyChanged)
    // A transfer is running but does not contend with this folder's disk:
    // keep listing folder details and previews, but coalesce watcher
    // refreshes over a longer window so a folder receiving thousands of
    // files is not re-listed several times per second.
    Q_PROPERTY(bool transferActive READ transferActive WRITE setTransferActive NOTIFY transferActiveChanged)
    Q_PROPERTY(bool folderPreviewsEnabled READ folderPreviewsEnabled WRITE setFolderPreviewsEnabled NOTIFY folderPreviewsEnabledChanged)
    // File chooser filters: shell globs ("*.png", case-insensitive) and MIME
    // types ("image/png", "image/*", or a parent type such as "text/plain").
    // A file is listed when it matches any of them; folders always are.
    // With directoriesOnly, files are not listed at all.
    Q_PROPERTY(QStringList nameFilters READ nameFilters WRITE setNameFilters NOTIFY entryFilterChanged)
    Q_PROPERTY(QStringList mimeFilters READ mimeFilters WRITE setMimeFilters NOTIFY entryFilterChanged)
    Q_PROPERTY(bool directoriesOnly READ directoriesOnly WRITE setDirectoriesOnly NOTIFY entryFilterChanged)

public:
    enum Roles {
        NameRole = Qt::UserRole + 1,
        UrlRole,
        LocalPathRole,
        IsDirRole,
        SizeRole,
        ModifiedRole,
        CreatedRole,
        SuffixRole,
        HiddenRole,
        MimeTypeRole,
        SystemIconNameRole,
        VideoInfoRole,
        ChildCountRole,
        FolderPreviewPathsRole,
        LinkTypeRole,
        LinkTargetRole,
        PreviewRevisionRole,
        GitStatusRole
    };

    explicit DirectoryModel(QObject *parent = nullptr);
    ~DirectoryModel() override;

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString location() const { return m_location.toString(); }
    ContentIndexModel *contentIndexSource() const;
    QString parentLocation() const;
    QString displayLocation() const;
    bool remote() const { return !m_location.isLocalFile(); }
    bool loading() const { return m_loading; }
    QString errorString() const { return m_errorString; }
    bool showHidden() const { return m_showHidden; }
    QString hiddenPlacement() const { return m_hiddenPlacement; }
    QString sortMode() const { return m_sortMode; }
    bool sortAscending() const { return m_sortAscending; }
    QString googleAccessToken() const { return m_googleAccessToken; }
    QString oneDriveAccessToken() const { return m_oneDriveAccessToken; }
    bool searchActive() const { return !m_searchQuery.isEmpty(); }
    QString searchQuery() const { return m_searchQuery; }
    bool searchEverywhere() const { return m_searchEverywhere; }
    QString searchSessionId() const { return m_activeSearchSessionId; }
    qint64 storageTotalBytes() const { return m_storageTotalBytes; }
    qint64 storageAvailableBytes() const { return m_storageAvailableBytes; }
    bool heavyIoBusy() const { return m_heavyIoBusy; }
    bool transferActive() const { return m_transferActive; }
    bool folderPreviewsEnabled() const { return m_folderPreviewsEnabled; }
    QStringList nameFilters() const { return m_entryFilter.names; }
    QStringList mimeFilters() const { return m_entryFilter.mimes; }
    bool directoriesOnly() const { return m_entryFilter.directoriesOnly; }
    void setNameFilters(const QStringList &value);
    void setMimeFilters(const QStringList &value);
    void setDirectoriesOnly(bool value);

    // Immutable once built, so listing workers can use a copy.
    struct EntryFilter {
        QStringList names;
        QStringList mimes;
        QList<QRegularExpression> globs;
        bool directoriesOnly = false;
        bool active() const { return directoriesOnly || !names.isEmpty() || !mimes.isEmpty(); }
        bool accepts(const QString &name, bool isDir, const QString &mimeType) const;
    };

    bool gitEnabled() const { return m_gitEnabled; }
    void setGitEnabled(bool enabled);
    bool monitoringEnabled() const { return m_monitoringEnabled; }
    void setMonitoringEnabled(bool enabled) { m_monitoringEnabled = enabled; m_localWatcher.setEnabled(enabled); }
    void setLocation(const QString &location);
    void setContentIndexSource(ContentIndexModel *source);
    void setShowHidden(bool value);
    void setHiddenPlacement(const QString &value);
    void setSortMode(const QString &value);
    void setSortAscending(bool value);
    void setGoogleAccessToken(const QString &value);
    void setOneDriveAccessToken(const QString &value);
    void setHeavyIoBusy(bool value);
    void setTransferActive(bool value);
    void setFolderPreviewsEnabled(bool value);

    Q_INVOKABLE void refresh();
    Q_INVOKABLE void requestRefresh();
    Q_INVOKABLE QString formatBytes(qint64 bytes) const;
    Q_INVOKABLE QVariantMap itemAt(int row) const;
    Q_INVOKABLE QVariantList itemsForUrls(const QStringList &urls) const;
    Q_INVOKABLE QVariantList allItemUrls() const;
    Q_INVOKABLE int indexOfUrl(const QString &itemUrl) const;
    // The entry of `ancestor` that leads to the current location: "a" for
    // /x when /x/a/b is open. "" when `ancestor` does not contain it.
    Q_INVOKABLE QString childTowards(const QString &ancestor) const;
    // The given URLs that still have a row, in their original order. One pass
    // over the model instead of indexOfUrl() per URL, which made large
    // selections (select all on tens of thousands of results) quadratic.
    Q_INVOKABLE QStringList presentUrls(const QStringList &urls) const;
    // Like itemsForUrls() in view order, but only the fields selection-wide
    // menu checks need (itemUrl, name, localPath, isDir, mimeType). Building the
    // full item map for every row of a huge selection took about a second.
    Q_INVOKABLE QVariantList selectionEntries(const QStringList &urls) const;
    // Compact rows for the grouped category view, optionally filtered by a
    // case-insensitive name substring. Unlike itemAt() it skips Git status and
    // derived roles, and gives times as epoch milliseconds: a 22k-file
    // category was spending seconds in per-row itemAt() calls and JS Dates.
    Q_INVOKABLE QVariantList categoryEntries(const QString &nameFilter = QString()) const;
    // {files, dirs, bytes} for the given URLs in one pass; bytes sums files
    // only (folder contents are not counted here).
    Q_INVOKABLE QVariantMap selectionSummary(const QStringList &urls) const;
    Q_INVOKABLE QVariantList pathCompletions(const QString &input) const;
    Q_INVOKABLE void requestVideoMetadata(int row);
    Q_INVOKABLE void googleCreateFolder(const QString &name);
    Q_INVOKABLE void googleRenameItem(const QString &itemUrl, const QString &newName);
    Q_INVOKABLE void googleTrashItem(const QString &itemUrl);
    Q_INVOKABLE void googleDeleteItem(const QString &itemUrl);
    Q_INVOKABLE void googleUploadFile(const QString &localPathOrUrl);
    Q_INVOKABLE void googleOpenItem(const QString &itemUrl);
    Q_INVOKABLE void oneDriveCreateFolder(const QString &name);
    Q_INVOKABLE void oneDriveRenameItem(const QString &itemUrl, const QString &newName);
    Q_INVOKABLE void oneDriveTrashItem(const QString &itemUrl);
    Q_INVOKABLE void oneDriveDeleteItem(const QString &itemUrl);
    Q_INVOKABLE void search(const QString &query, bool everywhere = false);
    Q_INVOKABLE void clearSearch();
    Q_INVOKABLE void cancelSearchForInput();
    Q_INVOKABLE QString detachSearchSession();
    Q_INVOKABLE bool restoreSearchSession(const QString &sessionId);
    Q_INVOKABLE void releaseSearchSession(const QString &sessionId);

    // True while locationChanged() reports that the server opened another
    // folder than the one asked for (sftp://host opens the home folder). This
    // replaces the location; it is not a new step in the history.
    Q_INVOKABLE bool followingRedirection() const { return m_followingRedirection; }

signals:
    void gitEnabledChanged();
    void refreshCompleted();
    void locationChanged();
    void contentIndexSourceChanged();
    void countChanged();
    void loadingChanged();
    void errorStringChanged();
    void showHiddenChanged();
    void hiddenPlacementChanged();
    void sortModeChanged();
    void sortAscendingChanged();
    void googleAccessTokenChanged();
    void oneDriveAccessTokenChanged();
    void googleOperationFinished(bool success, const QString &message);
    void oneDriveOperationFinished(bool success, const QString &message);
    void refreshAboutToStart(bool preserveView);
    void searchChanged();
    void storageInfoChanged();
    void heavyIoBusyChanged();
    void transferActiveChanged();
    void folderPreviewsEnabledChanged();
    void entryFilterChanged();

private:
    friend struct DirectoryModelTestAccess;
    struct Entry {
        QString name;
        QUrl url;
        QString localPath;
        bool isDir = false;
        qint64 size = 0;
        QDateTime modified;
        QDateTime created;
        // When the file arrived in its folder: the download receipt for
        // Recent, otherwise the inode change time (moves and copies set it).
        // Loaded with creation dates, only for the sorts that use them.
        QDateTime added;
        QString suffix;
        bool hidden = false;
        QString mimeType;
        QString systemIconName;
        QString videoInfo;
        int childCount = -1;
        QStringList folderPreviewPaths;
        QString linkType;
        QString linkTarget;
        QString previewRevision;
    };

    // Only this bounded mailbox crosses the worker/UI boundary. Session
    // caches and the visible model remain owned by the UI thread.
    struct SearchStream {
        QMutex mutex;
        QWaitCondition spaceAvailable;
        QQueue<QVector<Entry>> batches;
        int frontOffset = 0;
        int pendingCount = 0;
        bool finished = false;
        QString error;
    };

    struct SearchSession {
        QString id;
        QUrl originLocation;
        QString query;
        bool everywhere = false;
        bool complete = false;
        QVector<Entry> items;
        QSet<QString> seenUrls;
        QPointer<KIO::ListJob> job;
        std::shared_ptr<std::atomic_bool> canceled;
        std::shared_ptr<SearchStream> stream;
    };

    struct LocalLoadResult {
        QVector<Entry> items;
        QString absolutePath;
        QString error;
        qint64 storageTotalBytes = 0;
        qint64 storageAvailableBytes = 0;
        QString directoryStamp;
    };

    void refreshInternal(bool preserveView);
    void setLoading(bool value);
    void setErrorString(const QString &value);
    void loadLocal(bool incremental);
    void loadIndexedCategory(bool incremental = false);
    void sortEntriesVector(QVector<Entry> &entries) const;
    void reconcileLocalEntries(QVector<Entry> target);
    void loadKio();
    void loadTrashLocal(const QString &localPath, const QUrl &trashLocation, int generation);
    QString resolveTrashLocalPath(const QUrl &trashUrl) const;
    void rememberTrashLocalEntry(const Entry &entry);
    void cancelKioListing();
    void appendKioEntries(QVector<Entry> entries);
    void loadHomeTrashPreview(int generation);
    void loadGoogleDrive();
    void loadOneDrive();
    void loadSearch(bool incremental = false);
    QSharedPointer<SearchSession> createSearchSession(const QString &query, bool everywhere);
    void appendSearchBatch(const QString &sessionId, QVector<Entry> batch);
    void queueSearchBatch(const QString &sessionId, QVector<Entry> batch);
    void drainSearchResults();
    void finishSearchSession(const QString &sessionId, const QString &error = QString());
    void cancelSearchSession(const QString &sessionId, bool remove);
    void requestGoogleDrivePage(const QString &folderId, const QString &pageToken, int generation);
    void requestGoogleDriveFolderMetadata(const QString &folderId, int generation);
    void requestOneDrivePage(const QString &folderId, const QUrl &nextUrl, int generation);
    void requestOneDriveFolderMetadata(const QString &folderId, int generation);
    void finishGoogleOperation(QNetworkReply *reply, const QString &successMessage, bool refreshAfter = true);
    void startGoogleResumableUpload(const QString &localPath);
    QString googleFileIdFromUrl(const QString &itemUrl) const;
    const Entry *entryForUrl(const QString &itemUrl) const;
    QNetworkRequest googleRequest(const QUrl &url) const;
    QString googleApiError(const QByteArray &payload, const QString &fallback) const;
    QString oneDriveFileIdFromUrl(const QString &itemUrl) const;
    QNetworkRequest oneDriveRequest(const QUrl &url) const;
    QString oneDriveApiError(const QByteArray &payload, const QString &fallback) const;
    void finishOneDriveOperation(QNetworkReply *reply, const QString &successMessage, bool refreshAfter = true);
    void sortEntries();
    void watchLocalDirectory(const QString &path);
    void checkLocalDirectoryFreshness();
    void watchLocalFiles(const QVector<Entry> &entries);
    void installLocalFileWatchBatch();
    void refreshLocalFileMetadata();
    void settleVideoPreviews();
    void schedulePreviewSettlement(const QString &path);
    void updateStorageInfo();
    void scheduleVideoMetadata();
    void startNextVideoProbe(int generation);
    void stopActiveVideoProbe();
    void applyVideoMetadata(const QString &localPath, const QString &videoInfo, int generation);
    static QUrl normalizeLocation(const QString &location);

    QUrl m_location;
    bool m_followingRedirection = false;
    QPointer<ContentIndexModel> m_contentIndexSource;
    QVector<Entry> m_items;
    QString m_gitRoot;
    bool m_gitEnabled = true; // Standalone native models retain their existing default; QML opts out.
    bool m_loading = false;
    QString m_errorString;
    bool m_showHidden = false;
    QString m_hiddenPlacement = QStringLiteral("normal");
    QString m_sortMode = QStringLiteral("name");
    bool m_sortAscending = true;
    QString m_normalSortMode = QStringLiteral("name");
    bool m_normalSortAscending = true;
    QString m_categorySortMode = QStringLiteral("date");
    bool m_categorySortAscending = false;
    // Whether the category rows were loaded with birth/added times.
    bool m_categoryExtraDatesLoaded = false;
    QString m_googleAccessToken;
    QString m_oneDriveAccessToken;
    QString m_googleFolderId = QStringLiteral("root");
    QString m_googleParentId;
    QString m_googleFolderName = QStringLiteral("Google Drive");
    int m_googleGeneration = 0;
    QString m_oneDriveFolderId = QStringLiteral("root");
    QString m_oneDriveParentId;
    QString m_oneDriveFolderName = QStringLiteral("OneDrive");
    QString m_oneDriveDriveId;
    int m_oneDriveGeneration = 0;
    QString m_searchQuery;
    bool m_searchEverywhere = false;
    int m_searchGeneration = 0;
    QString m_activeSearchSessionId;
    quint64 m_searchSessionCounter = 0;
    QHash<QString, QSharedPointer<SearchSession>> m_searchSessions;
    QTimer m_searchResultTimer;
    int m_localGeneration = 0;
    // The local listing currently running (0: none) and whether a watcher
    // refresh arrived meanwhile. Automatic refreshes never run a second full
    // listing of the same folder in parallel; they are folded into one rerun.
    int m_runningLocalGeneration = 0;
    QString m_runningLocalPath;
    bool m_localReloadPending = false;
    int m_kioGeneration = 0;
    QPointer<KIO::ListJob> m_kioJob;
    QHash<QString, QString> m_trashLocalPaths;
    QPointer<KIO::ListJob> m_searchJob;
    QNetworkAccessManager m_network;
    DirectoryWatchSubscription m_localWatcher;
    bool m_monitoringEnabled = true;
    QTimer m_localRefreshTimer;
    QTimer m_localDirectoryHealthTimer;
    QString m_lastObservedDirectoryPath;
    QString m_lastObservedDirectoryStamp;
    bool m_lastObservedDirectoryStampKnown = false;
    bool m_freshnessProbeRunning = false;
    QTimer m_localMetadataTimer;
    QTimer m_localWatchInstallTimer;
    QTimer m_previewSettleTimer;
    QSet<QString> m_pendingPreviewPaths;
    QStringList m_localWatchQueue;
    QSet<QString> m_pendingLocalMetadataPaths;
    qint64 m_storageTotalBytes = 0;
    qint64 m_storageAvailableBytes = 0;
    bool m_heavyIoBusy = false;
    bool m_transferActive = false;
    bool m_folderPreviewsEnabled = true;
    EntryFilter m_entryFilter;
    bool m_refreshDeferredByHeavyIo = false;
    QQueue<QString> m_videoProbeQueue;
    QSet<QString> m_videoProbePending;
    QPointer<QProcess> m_activeVideoProbe;
    bool m_videoProbeAvailable = false;
    int m_videoProbeGeneration = 0;
};
