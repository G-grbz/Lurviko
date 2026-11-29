#include "terminalsupport.h"

#include <QFile>
#include <QFileInfo>
#include <QFontDatabase>
#include <QSet>
#include <QVariantMap>
#include <QtQml/qqml.h>

#include <pwd.h>
#include <unistd.h>

#ifdef LURVIKO_HAS_EMBEDDED_TERMINAL
#include "terminalview.h"
#endif

void LurvikoTerminal::registerQmlTypes()
{
#ifdef LURVIKO_HAS_EMBEDDED_TERMINAL
    qmlRegisterType<TerminalView>("Lurviko.Backend", 1, 0, "TerminalView");
#endif
    // Builds without Zig have no embedded terminal; QML then falls back to
    // the external terminal for the panel shortcut.
    qmlRegisterSingletonType<TerminalSupport>("Lurviko.Backend", 1, 0, "TerminalSupport",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new TerminalSupport; });
}

TerminalSupport::TerminalSupport(QObject *parent)
    : QObject(parent)
{
}

bool TerminalSupport::available() const
{
#ifdef LURVIKO_HAS_EMBEDDED_TERMINAL
    return true;
#else
    return false;
#endif
}

QStringList TerminalSupport::monospaceFamilies() const
{
    if (m_families.isEmpty()) {
        for (const QString &family : QFontDatabase::families())
            if (QFontDatabase::isFixedPitch(family) && !QFontDatabase::isPrivateFamily(family))
                m_families.append(family);
        m_families.sort(Qt::CaseInsensitive);
    }
    return m_families;
}

QString TerminalSupport::defaultMonospaceFamily() const
{
    return QFontDatabase::systemFont(QFontDatabase::FixedFont).family();
}

QString TerminalSupport::defaultShell() const
{
    const QString fromEnvironment = qEnvironmentVariable("SHELL");
    if (!fromEnvironment.isEmpty() && QFileInfo(fromEnvironment).isExecutable())
        return fromEnvironment;
    if (const passwd *entry = ::getpwuid(::getuid()); entry && entry->pw_shell && *entry->pw_shell)
        return QString::fromLocal8Bit(entry->pw_shell);
    return QStringLiteral("/bin/sh");
}

QVariantList TerminalSupport::shells() const
{
    QStringList candidates;
    QFile list(QStringLiteral("/etc/shells"));
    if (list.open(QIODevice::ReadOnly | QIODevice::Text)) {
        for (const QByteArray &raw : list.readAll().split('\n')) {
            const QString line = QString::fromLocal8Bit(raw).trimmed();
            if (line.startsWith(u'/'))
                candidates.append(line);
        }
    }
    for (const char *path : {"/usr/bin/bash", "/usr/bin/zsh", "/usr/bin/fish", "/bin/bash", "/bin/zsh", "/usr/bin/nu"})
        candidates.append(QString::fromLatin1(path));

    // One entry per shell name, preferring /usr/bin, skipping non-login
    // helpers such as git-shell or nologin.
    QVariantList shells;
    QSet<QString> seen;
    const QSet<QString> skipped{QStringLiteral("git-shell"), QStringLiteral("nologin"), QStringLiteral("false"),
                                QStringLiteral("systemd-home-fallback-shell"), QStringLiteral("rbash")};
    std::stable_sort(candidates.begin(), candidates.end(), [](const QString &a, const QString &b) {
        return a.startsWith(QLatin1String("/usr/bin/")) && !b.startsWith(QLatin1String("/usr/bin/"));
    });
    for (const QString &path : candidates) {
        const QFileInfo info(path);
        const QString name = info.fileName();
        if (seen.contains(name) || skipped.contains(name) || !info.isExecutable())
            continue;
        seen.insert(name);
        shells.append(QVariantMap{{QStringLiteral("path"), path}, {QStringLiteral("name"), name}});
    }
    return shells;
}
