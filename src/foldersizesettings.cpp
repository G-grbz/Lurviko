#include "foldersizesettings.h"
#include "directorysizeindex.h"

#include <QSettings>

namespace {
const QString kEnabledKey = QStringLiteral("FolderSizes/enabled");
}

FolderSizeSettings::FolderSizeSettings()
    : m_enabled(QSettings().value(kEnabledKey, false).toBool())
{
    auto *index = DirectorySizeIndex::instance();
    index->setEnabled(m_enabled);
    connect(index, &DirectorySizeIndex::cacheCleared, this, &FolderSizeSettings::refreshCacheBytes);
}

FolderSizeSettings *FolderSizeSettings::instance()
{
    static FolderSizeSettings settings;
    return &settings;
}

void FolderSizeSettings::setEnabled(bool enabled)
{
    if (m_enabled == enabled)
        return;
    m_enabled = enabled;
    QSettings().setValue(kEnabledKey, enabled);
    DirectorySizeIndex::instance()->setEnabled(enabled);
    emit enabledChanged();
}

void FolderSizeSettings::refreshCacheBytes()
{
    const qint64 bytes = DirectorySizeIndex::instance()->cacheBytes();
    if (bytes == m_cacheBytes)
        return;
    m_cacheBytes = bytes;
    emit cacheBytesChanged();
}

void FolderSizeSettings::clearCache()
{
    // Stopping first makes every view let go of its totals; the new
    // collection then waits until the old files are gone.
    const bool restart = m_enabled;
    setEnabled(false);
    DirectorySizeIndex::instance()->clearCache();
    if (restart)
        setEnabled(true);
}
