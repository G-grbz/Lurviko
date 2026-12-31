#include "openwithmodel.h"

#include <QCoreApplication>
#include <QMimeDatabase>
#include <QPointer>
#include <QProcess>
#include <QSettings>
#include <QSet>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <algorithm>

#include <KApplicationTrader>
#include <KConfigGroup>
#include <KSharedConfig>
#include <KService>
#include <KIO/ApplicationLauncherJob>
#include <KIO/OpenUrlJob>
#include <KJob>

namespace {

QString canonicalMimeType(const QString &mimeType)
{
    const QMimeType type = QMimeDatabase().mimeTypeForName(mimeType);
    return type.isValid() ? type.name() : mimeType;
}

// Defaults chosen here that the KDE service cache does not contain yet. The
// cache is rebuilt by another process and re-read with a delay; until then
// every pane must already open files with the new choice.
QHash<QString, QString> &pendingDefaults()
{
    static QHash<QString, QString> defaults;
    return defaults;
}

KService::Ptr preferredApplication(const QString &mimeType)
{
    if (!pendingDefaults().isEmpty()) {
        const QString pending = pendingDefaults().value(canonicalMimeType(mimeType));
        if (!pending.isEmpty()) {
            if (const KService::Ptr service = KService::serviceByDesktopName(pending))
                return service;
        }
    }
    return KApplicationTrader::preferredService(mimeType);
}

// mimeapps.list may also hold entries under old names of the same type, such
// as video/x-m4v for video/mp4. KService merges them with the real entry at
// equal priority, so an application left there could win over the new default.
void applyDefaultToAliases(const QString &mimeType, const QString &storageId)
{
    const auto config = KSharedConfig::openConfig(QStringLiteral("mimeapps.list"), KConfig::NoGlobals,
                                                  QStandardPaths::GenericConfigLocation);
    KConfigGroup defaults(config, QStringLiteral("Default Applications"));
    KConfigGroup removed(config, QStringLiteral("Removed Associations"));
    const QStringList aliases = QMimeDatabase().mimeTypeForName(mimeType).aliases();
    for (const QString &alias : aliases) {
        if (defaults.hasKey(alias))
            defaults.writeXdgListEntry(alias, {storageId});
    }
    // A default that is also listed as removed would be ignored.
    for (const QString &name : QStringList{mimeType} + aliases) {
        QStringList entries = removed.readXdgListEntry(name);
        if (entries.removeAll(storageId) == 0)
            continue;
        if (entries.isEmpty())
            removed.deleteEntry(name);
        else
            removed.writeXdgListEntry(name, entries);
    }
    config->sync();
}

// Case- and accent-insensitive form, so "muzik" and "MÜZİK" find "Müzik".
QString searchable(const QString &text)
{
    QString result;
    const QString decomposed = text.normalized(QString::NormalizationForm_KD).toLower();
    result.reserve(decomposed.size());
    for (const QChar c : decomposed) {
        if (c.isMark())
            continue;
        result += c == QChar(0x0131) ? QLatin1Char('i') : c;
    }
    return result.normalized(QString::NormalizationForm_KD).remove(QChar(0x0307));
}

}

OpenWithModel::OpenWithModel(QObject *parent)
    : QAbstractListModel(parent)
{
}

int OpenWithModel::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : m_apps.size();
}

QVariant OpenWithModel::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_apps.size())
        return {};

    const AppEntry &entry = m_apps.at(index.row());
    switch (role) {
    case NameRole: return entry.name;
    case IconNameRole: return entry.iconName;
    case DesktopEntryRole: return entry.desktopEntry;
    case IsDefaultRole: return entry.isDefault;
    default: return {};
    }
}

QHash<int, QByteArray> OpenWithModel::roleNames() const
{
    return {
        {NameRole, "name"},
        {IconNameRole, "iconName"},
        {DesktopEntryRole, "desktopEntry"},
        {IsDefaultRole, "isDefault"}
    };
}

void OpenWithModel::setContext(const QString &itemUrl, const QString &mimeType)
{
    const bool changed = m_itemUrl != itemUrl || m_mimeType != mimeType || m_itemUrls != QStringList{itemUrl};
    m_itemUrl = itemUrl;
    m_itemUrls = itemUrl.isEmpty() ? QStringList{} : QStringList{itemUrl};
    m_mimeType = mimeType;
    if (changed)
        emit contextChanged();
    refresh();
}

void OpenWithModel::setContextMany(const QStringList &itemUrls)
{
    QStringList clean;
    clean.reserve(itemUrls.size());
    QSet<QString> seen;
    seen.reserve(itemUrls.size());
    for (const QString &url : itemUrls) {
        // A QSet keeps "select all" on tens of thousands of files linear;
        // QStringList::contains() per item was quadratic.
        if (!url.trimmed().isEmpty() && !seen.contains(url)) {
            seen.insert(url);
            clean.push_back(url);
        }
    }

    const QString first = clean.isEmpty() ? QString() : clean.constFirst();
    const bool changed = m_itemUrls != clean || m_itemUrl != first || !m_mimeType.isEmpty();
    m_itemUrls = clean;
    m_itemUrl = first;
    m_mimeType.clear();
    if (changed)
        emit contextChanged();
    refresh();
}

void OpenWithModel::rebuildQuickApps()
{
    QVariantList quick;
    const int count = std::min(4, int(m_apps.size()));
    for (int i = 0; i < count; ++i) {
        const AppEntry &entry = m_apps.at(i);
        QVariantMap map;
        map.insert(QStringLiteral("name"), entry.name);
        map.insert(QStringLiteral("iconName"), entry.iconName);
        map.insert(QStringLiteral("desktopEntry"), entry.desktopEntry);
        map.insert(QStringLiteral("isDefault"), entry.isDefault);
        quick.push_back(map);
    }
    if (quick != m_quickApps) {
        m_quickApps = quick;
        emit quickAppsChanged();
    }
}

void OpenWithModel::refresh()
{
    beginResetModel();
    m_apps.clear();
    m_defaultDesktopEntry.clear();
    m_defaultApplicationName.clear();
    m_defaultApplicationIconName.clear();
    m_defaultApplicationNames.clear();

    QStringList mimeTypes;
    QMimeDatabase db;
    if (m_itemUrls.size() == 1 && !m_mimeType.trimmed().isEmpty()
            && m_mimeType != QStringLiteral("application/octet-stream")) {
        mimeTypes.push_back(m_mimeType.trimmed());
    } else {
        // Resolve one MIME type per file extension instead of per file:
        // mimeTypeForUrl() may read file contents, which for a large
        // selection blocked the UI for tens of seconds. Files without an
        // extension still need content sniffing; cap how many are read.
        QSet<QString> resolvedSuffixes;
        int sniffed = 0;
        constexpr int maximumSniffed = 256;
        for (const QString &itemUrl : m_itemUrls) {
            const QUrl url = QUrl::fromUserInput(itemUrl);
            const QString fileName = url.fileName();
            const qsizetype dot = fileName.lastIndexOf(QLatin1Char('.'));
            const QString suffix = dot > 0 ? fileName.mid(dot + 1).toLower() : QString();
            if (!suffix.isEmpty()) {
                if (resolvedSuffixes.contains(suffix))
                    continue;
                resolvedSuffixes.insert(suffix);
            } else if (++sniffed > maximumSniffed) {
                continue;
            }
            const QString mime = db.mimeTypeForUrl(url).name();
            if (!mime.isEmpty() && !mimeTypes.contains(mime))
                mimeTypes.push_back(mime);
        }
    }

    m_resolvedMimeType = m_itemUrls.size() == 1 && mimeTypes.size() == 1
        ? canonicalMimeType(mimeTypes.constFirst()) : QString();

    if (!mimeTypes.isEmpty()) {
        // Each file opens with its own type's default (openDefaults groups
        // by application). Different MIME types often share one application
        // (.txt and .md in Kate); then the selection has a single default too.
        KService::Ptr shared;
        bool uniform = true;
        for (const QString &mime : std::as_const(mimeTypes)) {
            const KService::Ptr preferred = preferredApplication(mime);
            if (!preferred || !preferred->isApplication()) {
                uniform = false;
                continue;
            }
            if (!m_defaultApplicationNames.contains(preferred->name()))
                m_defaultApplicationNames.push_back(preferred->name());
            if (!shared)
                shared = preferred;
            else if (shared->desktopEntryName() != preferred->desktopEntryName())
                uniform = false;
        }
        if (uniform && shared) {
            m_defaultDesktopEntry = shared->desktopEntryName();
            m_defaultApplicationName = shared->name();
            m_defaultApplicationIconName = shared->icon();
        }

        QSet<QString> availableEntries;
        QHash<QString, AppEntry> appByDesktop;
        QStringList applicationOrder;

        for (const QString &mime : mimeTypes) {
            const KService::List services = KApplicationTrader::queryByMimeType(mime);
            for (const KService::Ptr &service : services) {
                if (!service || !service->isApplication() || service->noDisplay())
                    continue;
                const QString desktopEntry = service->desktopEntryName();
                if (desktopEntry.isEmpty())
                    continue;

                if (!availableEntries.contains(desktopEntry)) {
                    availableEntries.insert(desktopEntry);
                    applicationOrder.push_back(desktopEntry);
                }
                if (!appByDesktop.contains(desktopEntry)) {
                    AppEntry entry;
                    entry.name = service->name();
                    entry.iconName = service->icon();
                    entry.desktopEntry = desktopEntry;
                    entry.isDefault = desktopEntry == m_defaultDesktopEntry;
                    appByDesktop.insert(desktopEntry, entry);
                }
            }
        }

        // “Open With” is intentionally a forced choice: for mixed MIME types,
        // offer the union of applications known for any selected file rather than
        // requiring one desktop entry to advertise every MIME type. The chosen
        // application receives the complete URL list.
        for (const QString &desktopEntry : applicationOrder) {
            if (appByDesktop.contains(desktopEntry))
                m_apps.push_back(appByDesktop.value(desktopEntry));
        }

        QSettings settings;
        const QStringList recent = settings.value(QStringLiteral("openWith/recentApplications")).toStringList();
        std::stable_sort(m_apps.begin(), m_apps.end(), [&recent, this](const AppEntry &a, const AppEntry &b) {
            const int aiRaw = recent.indexOf(a.desktopEntry);
            const int biRaw = recent.indexOf(b.desktopEntry);
            const int ai = aiRaw < 0 ? 100000 : aiRaw;
            const int bi = biRaw < 0 ? 100000 : biRaw;
            if (ai != bi)
                return ai < bi;
            if (a.isDefault != b.isDefault)
                return a.isDefault;
            return false;
        });
    }

    endResetModel();
    emit countChanged();
    emit defaultChanged();
    rebuildQuickApps();
}

void OpenWithModel::rememberApplication(const QString &desktopEntry)
{
    if (desktopEntry.isEmpty())
        return;
    QSettings settings;
    QStringList recent = settings.value(QStringLiteral("openWith/recentApplications")).toStringList();
    recent.removeAll(desktopEntry);
    recent.prepend(desktopEntry);
    while (recent.size() > 12)
        recent.removeLast();
    settings.setValue(QStringLiteral("openWith/recentApplications"), recent);
}

void OpenWithModel::openWith(const QString &desktopEntry)
{
    if (m_itemUrls.isEmpty() || desktopEntry.isEmpty())
        return;

    const KService::Ptr service = KService::serviceByDesktopName(desktopEntry);
    if (!service) {
        emit error(QStringLiteral("Application could not be found."));
        return;
    }

    QList<QUrl> urls;
    urls.reserve(m_itemUrls.size());
    for (const QString &itemUrl : m_itemUrls) {
        const QUrl url = QUrl::fromUserInput(itemUrl);
        if (url.isValid())
            urls.push_back(url);
    }
    if (urls.isEmpty())
        return;

    auto *job = new KIO::ApplicationLauncherJob(service, this);
    job->setUrls(urls);
    connect(job, &KJob::result, this, [this, job]() {
        if (job->error())
            emit error(job->errorString());
    });
    job->start();

    rememberApplication(desktopEntry);
    refresh();
}

void OpenWithModel::openDefault(const QString &itemUrl, const QString &mimeType)
{
    if (itemUrl.isEmpty())
        return;

    const QUrl url = QUrl::fromUserInput(itemUrl);
    if (!url.isValid()) {
        emit error(QStringLiteral("Invalid URL"));
        return;
    }

    QString resolvedMime = mimeType.trimmed();
    if (resolvedMime.isEmpty() || resolvedMime == QStringLiteral("application/octet-stream"))
        resolvedMime = QMimeDatabase().mimeTypeForUrl(url).name();

    const KService::Ptr preferred = resolvedMime.isEmpty()
        ? KService::Ptr{}
        : preferredApplication(resolvedMime);

    if (preferred && preferred->isApplication()) {
        auto *job = new KIO::ApplicationLauncherJob(preferred, this);
        job->setUrls({url});
        connect(job, &KJob::result, this, [this, job]() {
            if (job->error())
                emit error(job->errorString());
        });
        job->start();
        return;
    }

    auto *job = new KIO::OpenUrlJob(url, this);
    job->setRunExecutables(false);
    connect(job, &KJob::result, this, [this, job]() {
        if (job->error())
            emit error(job->errorString());
    });
    job->start();
}

bool OpenWithModel::hasPreferredApplication(const QString &itemUrl, const QString &mimeType) const
{
    const QUrl url = QUrl::fromUserInput(itemUrl);
    if (!url.isValid())
        return false;
    QString resolvedMime = mimeType.trimmed();
    if (resolvedMime.isEmpty() || resolvedMime == QStringLiteral("application/octet-stream"))
        resolvedMime = QMimeDatabase().mimeTypeForUrl(url).name();
    const KService::Ptr preferred = resolvedMime.isEmpty()
        ? KService::Ptr{} : preferredApplication(resolvedMime);
    return preferred && preferred->isApplication();
}

void OpenWithModel::openDefaults(const QStringList &itemUrls)
{
    struct LaunchGroup {
        KService::Ptr service;
        QList<QUrl> urls;
    };

    QHash<QString, LaunchGroup> groups;
    QList<QUrl> fallbackUrls;
    QMimeDatabase db;

    for (const QString &itemUrl : itemUrls) {
        const QUrl url = QUrl::fromUserInput(itemUrl);
        if (!url.isValid())
            continue;
        const QString mime = db.mimeTypeForUrl(url).name();
        const KService::Ptr preferred = mime.isEmpty() ? KService::Ptr{} : preferredApplication(mime);
        if (preferred && preferred->isApplication()) {
            const QString key = preferred->desktopEntryName();
            if (!groups.contains(key)) {
                LaunchGroup group;
                group.service = preferred;
                groups.insert(key, group);
            }
            groups[key].urls.push_back(url);
        } else {
            fallbackUrls.push_back(url);
        }
    }

    for (auto it = groups.cbegin(); it != groups.cend(); ++it) {
        auto *job = new KIO::ApplicationLauncherJob(it.value().service, this);
        job->setUrls(it.value().urls);
        connect(job, &KJob::result, this, [this, job]() {
            if (job->error())
                emit error(job->errorString());
        });
        job->start();
    }

    for (const QUrl &url : fallbackUrls) {
        auto *job = new KIO::OpenUrlJob(url, this);
        job->setRunExecutables(false);
        connect(job, &KJob::result, this, [this, job]() {
            if (job->error())
                emit error(job->errorString());
        });
        job->start();
    }
}

bool OpenWithModel::setDefaultApplication(const QString &desktopEntry)
{
    const QString mimeType = m_resolvedMimeType;
    if (mimeType.isEmpty() || desktopEntry.isEmpty())
        return false;

    const KService::Ptr service = KService::serviceByDesktopName(desktopEntry);
    if (!service) {
        emit error(QStringLiteral("Application could not be found."));
        return false;
    }

    KApplicationTrader::setPreferredService(mimeType, service);
    applyDefaultToAliases(mimeType, service->storageId());
    pendingDefaults().insert(mimeType, desktopEntry);
    refresh();

    // Owned by the application: closing this pane must not stop the rebuild.
    auto *process = new QProcess(QCoreApplication::instance());
    const auto settle = [process, mimeType, desktopEntry, model = QPointer<OpenWithModel>(this)]() {
        process->deleteLater();
        // KSycoca notices a new cache file only every 1.5 seconds.
        QTimer::singleShot(2000, QCoreApplication::instance(), [mimeType, desktopEntry, model]() {
            if (pendingDefaults().value(mimeType) != desktopEntry)
                return; // another application was chosen meanwhile
            pendingDefaults().remove(mimeType);
            const KService::Ptr effective = KApplicationTrader::preferredService(mimeType);
            if (model && (!effective || effective->desktopEntryName() != desktopEntry))
                emit model->error(QStringLiteral("The system did not accept the new default application."));
        });
    };
    connect(process, &QProcess::finished, process, settle);
    connect(process, &QProcess::errorOccurred, process, [settle](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            settle();
    });
    process->setStandardOutputFile(QProcess::nullDevice());
    process->setStandardErrorFile(QProcess::nullDevice());
    process->start(QStringLiteral("kbuildsycoca6"), QStringList{});
    return true;
}

QVariantList OpenWithModel::applicationChoices(const QString &filter) const
{
    const QString needle = searchable(filter.trimmed());
    const auto matches = [&needle](const QString &name, const QString &genericName, const QString &desktopEntry) {
        return needle.isEmpty() || searchable(name).contains(needle)
            || searchable(genericName).contains(needle) || searchable(desktopEntry).contains(needle);
    };
    const auto row = [](const QString &name, const QString &iconName, const QString &desktopEntry, bool isDefault) {
        return QVariantMap{{QStringLiteral("header"), false}, {QStringLiteral("name"), name},
                           {QStringLiteral("iconName"), iconName}, {QStringLiteral("desktopEntry"), desktopEntry},
                           {QStringLiteral("isDefault"), isDefault}};
    };
    const auto appendSection = [](QVariantList &result, const QString &section, const QVariantList &rows) {
        if (rows.isEmpty())
            return;
        result.push_back(QVariantMap{{QStringLiteral("header"), true}, {QStringLiteral("name"), section}});
        result += rows;
    };

    QSet<QString> listed;
    QVariantList recommended;
    for (const AppEntry &entry : m_apps) {
        listed.insert(entry.desktopEntry);
        const KService::Ptr service = KService::serviceByDesktopName(entry.desktopEntry);
        if (matches(entry.name, service ? service->genericName() : QString(), entry.desktopEntry))
            recommended.push_back(row(entry.name, entry.iconName, entry.desktopEntry, entry.isDefault));
    }

    KService::List services = KApplicationTrader::query([](const KService::Ptr &service) {
        return service->isApplication() && !service->noDisplay() && !service->exec().isEmpty();
    });
    std::sort(services.begin(), services.end(), [](const KService::Ptr &a, const KService::Ptr &b) {
        return QString::localeAwareCompare(a->name(), b->name()) < 0;
    });
    QVariantList others;
    for (const KService::Ptr &service : std::as_const(services)) {
        const QString desktopEntry = service->desktopEntryName();
        if (desktopEntry.isEmpty() || listed.contains(desktopEntry))
            continue;
        listed.insert(desktopEntry);
        if (matches(service->name(), service->genericName(), desktopEntry))
            others.push_back(row(service->name(), service->icon(), desktopEntry, false));
    }

    QVariantList result;
    appendSection(result, QStringLiteral("recommended"), recommended);
    appendSection(result, QStringLiteral("all"), others);
    return result;
}

QString OpenWithModel::nameForDesktopEntry(const QString &desktopEntry) const
{
    for (const AppEntry &entry : m_apps) {
        if (entry.desktopEntry == desktopEntry)
            return entry.name;
    }
    const KService::Ptr service = KService::serviceByDesktopName(desktopEntry);
    return service ? service->name() : QString();
}

int OpenWithModel::indexForDesktopEntry(const QString &desktopEntry) const
{
    for (int i = 0; i < m_apps.size(); ++i) {
        if (m_apps.at(i).desktopEntry == desktopEntry)
            return i;
    }
    return -1;
}
