// Shadows the installed kio-admin in tests. It has no worker entry point: every
// admin:/ job fails at once instead of asking the desktop for a password.
#include <QObject>

class AdminTestWorkerPlugin : public QObject
{
    Q_OBJECT
    Q_PLUGIN_METADATA(IID "org.kde.kio.worker.admin" FILE "admin_worker.json")
};

#include "admin_worker.moc"
