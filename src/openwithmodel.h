#pragma once

#include <QAbstractListModel>
#include <QString>
#include <QVector>
#include <QVariantList>
#include <QStringList>

class OpenWithModel : public QAbstractListModel
{
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(QString mimeType READ mimeType NOTIFY contextChanged)
    Q_PROPERTY(QString itemUrl READ itemUrl NOTIFY contextChanged)
    Q_PROPERTY(QString defaultDesktopEntry READ defaultDesktopEntry NOTIFY defaultChanged)
    Q_PROPERTY(QString defaultApplicationName READ defaultApplicationName NOTIFY defaultChanged)
    Q_PROPERTY(QString defaultApplicationIconName READ defaultApplicationIconName NOTIFY defaultChanged)
    // Distinct default applications of a (multi-)selection, one per app, in
    // selection order. One entry: every file opens in that application.
    Q_PROPERTY(QStringList defaultApplicationNames READ defaultApplicationNames NOTIFY defaultChanged)
    Q_PROPERTY(QVariantList quickApps READ quickApps NOTIFY quickAppsChanged)

public:
    enum Roles {
        NameRole = Qt::UserRole + 1,
        IconNameRole,
        DesktopEntryRole,
        IsDefaultRole
    };

    explicit OpenWithModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString mimeType() const { return m_mimeType; }
    QString itemUrl() const { return m_itemUrl; }
    QString defaultDesktopEntry() const { return m_defaultDesktopEntry; }
    QString defaultApplicationName() const { return m_defaultApplicationName; }
    QString defaultApplicationIconName() const { return m_defaultApplicationIconName; }
    QStringList defaultApplicationNames() const { return m_defaultApplicationNames; }
    QVariantList quickApps() const { return m_quickApps; }

    Q_INVOKABLE void setContext(const QString &itemUrl, const QString &mimeType);
    Q_INVOKABLE void setContextMany(const QStringList &itemUrls);
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void openWith(const QString &desktopEntry);
    Q_INVOKABLE void openDefault(const QString &itemUrl, const QString &mimeType = QString());
    // True when the item's type has a preferred desktop application.
    Q_INVOKABLE bool hasPreferredApplication(const QString &itemUrl, const QString &mimeType = QString()) const;
    Q_INVOKABLE void openDefaults(const QStringList &itemUrls);
    Q_INVOKABLE bool setDefaultApplication(const QString &desktopEntry);
    // Rows for the "More…" chooser: applications made for the selected types
    // first, then every other installed application. A row with "header" set
    // starts a section ("recommended" or "all"). An empty filter lists all.
    Q_INVOKABLE QVariantList applicationChoices(const QString &filter = QString()) const;
    Q_INVOKABLE QString nameForDesktopEntry(const QString &desktopEntry) const;
    Q_INVOKABLE int indexForDesktopEntry(const QString &desktopEntry) const;

signals:
    void countChanged();
    void contextChanged();
    void defaultChanged();
    void quickAppsChanged();
    void error(const QString &message);

private:
    struct AppEntry {
        QString name;
        QString iconName;
        QString desktopEntry;
        bool isDefault = false;
    };

    QVector<AppEntry> m_apps;
    QString m_mimeType;
    // Type the application list and the default belong to: m_mimeType, or the
    // detected type when the caller only knew "application/octet-stream".
    QString m_resolvedMimeType;
    QString m_itemUrl;
    QStringList m_itemUrls;
    QString m_defaultDesktopEntry;
    QString m_defaultApplicationName;
    QString m_defaultApplicationIconName;
    QStringList m_defaultApplicationNames;
    QVariantList m_quickApps;

    void rebuildQuickApps();
    void rememberApplication(const QString &desktopEntry);
};
