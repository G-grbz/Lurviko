#include "sftpdirectory.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFutureWatcher>
#include <QHostAddress>
#include <QLocale>
#include <QMessageAuthenticationCode>
#include <QProcess>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSettings>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <QtConcurrent/QtConcurrentRun>

#include <algorithm>
#include <memory>
#include <pwd.h>
#include <unistd.h>

namespace {

QString message(const char *en, const char *tr)
{
    const auto fallback = QLocale::system().language() == QLocale::Turkish ? "tr" : "en";
    return QString::fromUtf8(QSettings().value("ui/language", fallback).toString() == "tr" ? tr : en);
}

// Host names (RFC 1123 labels, underscores tolerated as in many LANs),
// IPv4 and IPv6 literals. Nothing that could become an option or a path.
bool validHost(const QString &host)
{
    if (host.isEmpty() || host.size() > 253 || host.startsWith('-'))
        return false;
    QHostAddress address;
    if (address.setAddress(host))
        return true;
    static const QRegularExpression name(QStringLiteral(
        "^(?=.{1,253}$)[A-Za-z0-9_](?:[A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?(?:\\.[A-Za-z0-9_](?:[A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?)*\\.?$"));
    return name.match(host).hasMatch();
}

bool validUser(const QString &user)
{
    static const QRegularExpression name(QStringLiteral("^[A-Za-z0-9_][A-Za-z0-9_.@\\\\$-]{0,63}$"));
    return user.isEmpty() || name.match(user).hasMatch();
}

struct Word { QString text; qsizetype start = 0; qsizetype end = 0; };

// "Key value", "Key=value", "Key = value" and quoted values, with their
// positions in the line so that one value can be replaced in place.
QList<Word> wordsWithPositions(const QString &line)
{
    QList<Word> result;
    Word current;
    bool quoted = false, inWord = false, separator = false;
    const auto finish = [&](qsizetype end) {
        if (inWord && !current.text.isEmpty()) {
            current.end = end;
            result << current;
        }
        current = {};
        inWord = false;
    };
    for (qsizetype i = 0; i < line.size(); ++i) {
        const QChar c = line.at(i);
        if (!quoted && c.isSpace()) { finish(i); continue; }
        // One '=' may stand between the key and its value.
        if (!quoted && c == '=' && !separator
                && ((result.isEmpty() && inWord) || (result.size() == 1 && !inWord))) {
            finish(i);
            separator = true;
            continue;
        }
        if (!inWord) { inWord = true; current.start = i; }
        if (c == '"') { quoted = !quoted; continue; }
        current.text += c;
    }
    finish(line.size());
    return result;
}

QStringList words(const QString &line)
{
    QStringList result;
    for (const auto &word : wordsWithPositions(line))
        result << word.text;
    return result;
}

// Lower-case keyword of a configuration line, "" for blanks and comments.
QString keyword(const QString &line)
{
    const QString trimmed = line.trimmed();
    if (trimmed.isEmpty() || trimmed.startsWith('#'))
        return {};
    const QStringList parts = words(trimmed);
    return parts.isEmpty() ? QString() : parts.first().toLower();
}

bool hostLineNames(const QString &line, const QString &alias)
{
    if (keyword(line) != QLatin1String("host"))
        return false;
    const QStringList parts = words(line);
    for (qsizetype i = 1; i < parts.size(); ++i)
        if (parts.at(i).compare(alias, Qt::CaseInsensitive) == 0)
            return true;
    return false;
}

// Patterns that make a Host line match something besides `alias`.
bool hostLineHasOthers(const QString &line, const QString &alias)
{
    const QStringList parts = words(line);
    for (qsizetype i = 1; i < parts.size(); ++i) {
        if (parts.at(i).startsWith('#'))
            break;
        if (!parts.at(i).startsWith('!') && parts.at(i).compare(alias, Qt::CaseInsensitive) != 0)
            return true;
    }
    return false;
}

// Replaces (or with an empty replacement removes) an alias in a Host line and
// leaves spacing, quoting and the other patterns alone.
QString replaceAlias(QString line, const QString &alias, const QString &replacement)
{
    const auto parts = wordsWithPositions(line);
    for (qsizetype i = parts.size() - 1; i >= 1; --i) {
        if (parts.at(i).text.compare(alias, Qt::CaseInsensitive) != 0)
            continue;
        if (!replacement.isEmpty())
            line.replace(parts.at(i).start, parts.at(i).end - parts.at(i).start, replacement);
        else if (i + 1 < parts.size())
            line.remove(parts.at(i).start, parts.at(i + 1).start - parts.at(i).start);
        else
            line.remove(parts.at(i - 1).end, parts.at(i).end - parts.at(i - 1).end);
    }
    return line;
}

// First line after the block that starts at `start`. Comments and blank lines
// at its end belong to whatever follows.
qsizetype blockEnd(const QStringList &lines, qsizetype start)
{
    qsizetype end = start + 1;
    for (qsizetype i = start + 1; i < lines.size(); ++i) {
        const QString key = keyword(lines.at(i));
        if (key == QLatin1String("host") || key == QLatin1String("match"))
            break;
        if (!key.isEmpty())
            end = i + 1;
    }
    return end;
}

bool blockIncludesFiles(const QStringList &lines, qsizetype start, qsizetype end)
{
    for (qsizetype i = start; i < end; ++i)
        if (keyword(lines.at(i)) == QLatin1String("include"))
            return true;
    return false;
}

void setBlockValue(QStringList &block, const QString &key, const QString &name, const QString &value)
{
    qsizetype first = -1;
    for (qsizetype i = 1; i < block.size() && first < 0; ++i)
        if (keyword(block.at(i)) == key)
            first = i;
    if (value.isEmpty()) {
        for (qsizetype i = block.size() - 1; i >= 1; --i)
            if (keyword(block.at(i)) == key)
                block.removeAt(i);
        return;
    }
    if (first >= 0) {
        const auto parts = wordsWithPositions(block.at(first));
        if (parts.size() > 1) {
            if (parts.at(1).text != value)
                block[first].replace(parts.at(1).start, parts.at(1).end - parts.at(1).start, value);
            return;
        }
        block.removeAt(first);
    }
    // Same indentation as the block's other settings.
    QString indent = QStringLiteral("    ");
    for (qsizetype i = 1; i < block.size(); ++i) {
        if (keyword(block.at(i)).isEmpty())
            continue;
        qsizetype width = 0;
        while (width < block.at(i).size() && block.at(i).at(width).isSpace()) ++width;
        indent = block.at(i).left(width);
        break;
    }
    const QString lineEnd = block.first().endsWith('\r') ? QStringLiteral("\r") : QString();
    block.insert(1, indent + name + ' ' + value + lineEnd);
}

// Reads the file as it is now; false when it is missing, too large or not
// UTF-8 (it could not be written back unchanged).
bool readSshFile(const QString &file, qint64 limit, QByteArray *data)
{
    QFile handle(file);
    if (!handle.open(QIODevice::ReadOnly) || handle.size() > limit)
        return false;
    *data = handle.readAll();
    return QString::fromUtf8(*data).toUtf8() == *data;
}

QString homeSsh()
{
    return QDir::homePath() + QStringLiteral("/.ssh");
}

QStringList expandInclude(const QString &pattern, const QString &sshDirectory)
{
    QString path = pattern;
    if (path.startsWith(QLatin1String("~/")))
        path = QDir::homePath() + path.mid(1);
    else if (!QDir::isAbsolutePath(path))
        path = sshDirectory + '/' + path;
    const QFileInfo info(path);
    const QDir dir = info.dir();
    if (!info.fileName().contains('*') && !info.fileName().contains('?'))
        return {info.filePath()};
    QStringList files;
    for (const auto &entry : dir.entryInfoList({info.fileName()}, QDir::Files, QDir::Name))
        files << entry.filePath();
    return files;
}

constexpr qint64 maximumConfigSize = 1024 * 1024;
constexpr qint64 maximumKnownHostsSize = 8 * 1024 * 1024;

struct Loaded { QVariantList config; QVariantList known; };

// Git hosting accepts SSH only for git: it has no files to browse over SFTP.
bool gitService(const QString &host, const QString &user)
{
    static const QStringList hosts{"github.com", "gitlab.com", "bitbucket.org", "codeberg.org",
                                   "aur.archlinux.org", "ssh.dev.azure.com", "vs-ssh.visualstudio.com",
                                   "git.sr.ht", "gitea.com", "salsa.debian.org", "invent.kde.org"};
    const QString name = host.toLower();
    for (const auto &service : hosts)
        if (name == service || name.endsWith('.' + service))
            return true;
    return user == QLatin1String("git") || user == QLatin1String("aur");
}

} // namespace

SftpDirectory::SftpDirectory(QObject *parent)
    : QObject(parent), m_sshDirectory(qEnvironmentVariable("LURVIKO_SSH_DIR", homeSsh())),
      m_avahi(QStandardPaths::findExecutable(QStringLiteral("avahi-browse")))
{
}

SftpDirectory::~SftpDirectory()
{
    stopDiscovery();
}

QString SftpDirectory::localUser() const
{
    if (const passwd *entry = ::getpwuid(::getuid()); entry && entry->pw_name)
        return QString::fromLocal8Bit(entry->pw_name);
    return qEnvironmentVariable("USER");
}

QVariantList SftpDirectory::parseConfig(const QString &file, const QString &sshDirectoryHint, int depth)
{
    QVariantList result;
    if (depth > 4)
        return result;
    QFile handle(file);
    if (!handle.open(QIODevice::ReadOnly | QIODevice::Text) || handle.size() > maximumConfigSize)
        return result;
    // Relative Include paths are relative to ~/.ssh (here: the top file's folder).
    const QString sshDirectory = sshDirectoryHint.isEmpty() ? QFileInfo(file).absolutePath() : sshDirectoryHint;
    QStringList block;          // aliases of the current Host block
    QVariantMap settings;       // HostName/User/Port of that block
    bool inMatch = false;
    const auto flush = [&] {
        for (const auto &alias : block) {
            const int port = settings.value("port", 22).toInt();
            result.append(QVariantMap{{"alias", alias}, {"hostName", settings.value("hostName", alias)},
                                      {"user", settings.value("user")}, {"port", port},
                                      {"file", file}});
        }
        block.clear();
        settings.clear();
    };
    for (const QString &raw : QString::fromUtf8(handle.readAll()).split('\n')) {
        const QString line = raw.trimmed();
        if (line.isEmpty() || line.startsWith('#'))
            continue;
        const QStringList parts = words(line);
        if (parts.isEmpty())
            continue;
        const QString key = parts.first().toLower();
        if (key == QLatin1String("include")) {
            for (int i = 1; i < parts.size(); ++i)
                for (const auto &included : expandInclude(parts.at(i), sshDirectory))
                    result += parseConfig(included, sshDirectory, depth + 1);
            continue;
        }
        if (key == QLatin1String("host")) {
            flush();
            inMatch = false;
            for (int i = 1; i < parts.size(); ++i) {
                const QString alias = parts.at(i);
                // Patterns and negations are rules, not servers to list.
                if (alias.contains('*') || alias.contains('?') || alias.startsWith('!'))
                    continue;
                if (validHost(alias))
                    block << alias;
            }
            continue;
        }
        if (key == QLatin1String("match")) {
            flush();
            inMatch = true;
            continue;
        }
        if (inMatch || block.isEmpty() || parts.size() < 2)
            continue;
        // First value wins, as in ssh(1).
        if (key == QLatin1String("hostname") && !settings.contains("hostName"))
            settings.insert("hostName", parts.at(1));
        else if (key == QLatin1String("user") && !settings.contains("user"))
            settings.insert("user", parts.at(1));
        else if (key == QLatin1String("port") && !settings.contains("port"))
            settings.insert("port", parts.at(1).toInt() > 0 && parts.at(1).toInt() < 65536 ? parts.at(1).toInt() : 22);
    }
    flush();
    return result;
}

QVariantList SftpDirectory::parseKnownHosts(const QString &file)
{
    QVariantList result;
    QFile handle(file);
    if (!handle.open(QIODevice::ReadOnly | QIODevice::Text) || handle.size() > maximumKnownHostsSize)
        return result;
    QStringList seen;
    for (const QString &raw : QString::fromUtf8(handle.readAll()).split('\n')) {
        QStringList parts = raw.trimmed().split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
        if (parts.size() < 2 || parts.first().startsWith('#'))
            continue;
        if (parts.first().startsWith('@')) {          // @cert-authority / @revoked
            if (parts.first() == QLatin1String("@revoked")) continue;
            parts.removeFirst();
        }
        for (QString host : parts.first().split(',')) {
            if (host.startsWith(QLatin1String("|1|")) || host.contains('*') || host.contains('?') || host.startsWith('!'))
                continue;                               // hashed or pattern
            int port = 22;
            static const QRegularExpression bracketed(QStringLiteral("^\\[(.+)\\]:(\\d+)$"));
            if (const auto match = bracketed.match(host); match.hasMatch()) {
                host = match.captured(1);
                port = match.captured(2).toInt();
            }
            if (!validHost(host))
                continue;
            const QString key = host.toLower() + ':' + QString::number(port);
            if (seen.contains(key))
                continue;
            seen << key;
            result.append(QVariantMap{{"host", host}, {"port", port}});
            if (result.size() >= 200)
                return result;
        }
    }
    return result;
}

void SftpDirectory::refresh()
{
    loadHosts();
    discover();
}

void SftpDirectory::loadHosts()
{
    const quint64 generation = ++m_generation;
    m_loading = true;
    emit hostsChanged();
    const QString directory = m_sshDirectory;
    auto *watcher = new QFutureWatcher<Loaded>(this);
    connect(watcher, &QFutureWatcher<Loaded>::finished, this, [this, watcher, generation] {
        Loaded loaded = watcher->result();
        watcher->deleteLater();
        if (generation != m_generation)
            return;
        QStringList configured;
        QVariantList config;
        for (const auto &value : loaded.config) {
            auto entry = value.toMap();
            const QString alias = entry.value("alias").toString();
            if (configured.contains(alias.toLower()))
                continue;
            if (gitService(entry.value("hostName").toString(), entry.value("user").toString())
                    || gitService(alias, QString())) {
                configured << alias.toLower() << entry.value("hostName").toString().toLower();
                continue;
            }
            configured << alias.toLower() << entry.value("hostName").toString().toLower();
            // The alias is what ssh (and KIO's libssh) resolve with the config.
            entry.insert("url", buildUrl(alias, QString(), 22, QString()));
            config.append(entry);
        }
        QVariantList known;
        for (const auto &value : loaded.known) {
            auto entry = value.toMap();
            const QString host = entry.value("host").toString();
            if (configured.contains(host.toLower()) || gitService(host, QString()))
                continue;
            entry.insert("url", buildUrl(host, QString(), entry.value("port").toInt(), QString()));
            known.append(entry);
        }
        m_configHosts = config;
        m_knownHosts = known;
        m_loading = false;
        emit hostsChanged();
    });
    watcher->setFuture(QtConcurrent::run([directory] {
        return Loaded{parseConfig(directory + QStringLiteral("/config")),
                      parseKnownHosts(directory + QStringLiteral("/known_hosts"))};
    }));
}

QString SftpDirectory::rewriteSshFile(const QString &file, const QByteArray &before, const QByteArray &after) const
{
    if (before == after)
        return {};
    const QString failure = message("Could not write %1.", "%1 yazılamadı.").arg(file);
    // Follow a link into e.g. a dotfiles folder instead of replacing it.
    const QString target = QFileInfo(file).canonicalFilePath();
    if (target.isEmpty())
        return failure;
    const auto ownerOnly = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
    // Always in ~/.ssh: next to an included file "Include conf.d/*" would
    // read the backup as configuration.
    QSaveFile backup(m_sshDirectory + '/' + QFileInfo(file).fileName() + QStringLiteral(".lurviko.bak"));
    if (!backup.open(QIODevice::WriteOnly) || !backup.setPermissions(ownerOnly)
            || backup.write(before) != before.size() || !backup.commit())
        return failure;
    // QSaveFile keeps the permissions of the file it replaces.
    QSaveFile output(target);
    if (!output.open(QIODevice::WriteOnly) || output.write(after) != after.size() || !output.commit())
        return failure;
    return {};
}

QString SftpDirectory::removeConfigHost(const QString &alias)
{
    QStringList files;
    for (const auto &value : parseConfig(m_sshDirectory + QStringLiteral("/config"))) {
        const auto entry = value.toMap();
        const QString file = entry.value("file").toString();
        if (entry.value("alias").toString().compare(alias, Qt::CaseInsensitive) == 0 && !files.contains(file))
            files << file;
    }
    if (files.isEmpty())
        return message("This server is no longer in the SSH configuration.", "Bu sunucu artık SSH yapılandırmasında yok.");
    struct Change { QString file; QByteArray before; QByteArray after; };
    QList<Change> changes;
    for (const QString &file : std::as_const(files)) {
        QByteArray data;
        if (!readSshFile(file, maximumConfigSize, &data))
            return message("Could not read %1.", "%1 okunamadı.").arg(file);
        QStringList lines = QString::fromUtf8(data).split('\n');
        for (qsizetype i = lines.size() - 1; i >= 0; --i) {
            if (!hostLineNames(lines.at(i), alias))
                continue;
            if (hostLineHasOthers(lines.at(i), alias)) {
                lines[i] = replaceAlias(lines.at(i), alias, QString());
                continue;
            }
            const qsizetype end = blockEnd(lines, i);
            if (blockIncludesFiles(lines, i, end))
                return message("This server's block includes other files. Edit %1 by hand.",
                               "Bu sunucunun bloğu başka dosyaları içeriyor (Include). %1 dosyasını elle düzenle.").arg(file);
            lines.remove(i, end - i);
            // Do not leave two blank lines where the block was.
            if (i < lines.size() && lines.at(i).trimmed().isEmpty() && (i == 0 || lines.at(i - 1).trimmed().isEmpty())
                    && lines.size() > 1)
                lines.removeAt(i);
        }
        changes << Change{file, data, lines.join('\n').toUtf8()};
    }
    for (const auto &change : std::as_const(changes))
        if (const QString error = rewriteSshFile(change.file, change.before, change.after); !error.isEmpty()) {
            loadHosts();
            return error;
        }
    loadHosts();
    return {};
}

QString SftpDirectory::updateConfigHost(const QString &alias, const QString &newAliasText,
                                        const QString &hostNameText, const QString &userText, int port)
{
    const QString newAlias = newAliasText.trimmed(), hostName = hostNameText.trimmed(), user = userText.trimmed();
    QVariantMap current;
    int blocks = 0;
    const bool renamed = newAlias.compare(alias, Qt::CaseInsensitive) != 0;
    for (const auto &value : parseConfig(m_sshDirectory + QStringLiteral("/config"))) {
        const auto entry = value.toMap();
        const QString name = entry.value("alias").toString();
        if (name.compare(alias, Qt::CaseInsensitive) == 0) {
            ++blocks;
            if (current.isEmpty()) current = entry;
        } else if (renamed && name.compare(newAlias, Qt::CaseInsensitive) == 0) {
            return message("This name is already used in the SSH configuration.", "Bu ad SSH yapılandırmasında zaten kullanılıyor.");
        }
    }
    if (current.isEmpty())
        return message("This server is no longer in the SSH configuration.", "Bu sunucu artık SSH yapılandırmasında yok.");
    if (renamed && blocks > 1)
        return message("This name is used in several blocks. Rename it in ~/.ssh/config by hand.",
                       "Bu ad birden çok blokta geçiyor. Adını ~/.ssh/config içinde elle değiştir.");
    if (!validHost(newAlias))
        return message("Use a name without spaces, e.g. home-server.", "Boşluksuz bir ad kullan, ör. ev-sunucusu.");
    // An unchanged value may use something this form does not write, like %h.
    if (hostName != current.value("hostName").toString() && (!validHost(hostName) || hostName.contains('%')))
        return message("Check the server name.", "Sunucu adını kontrol et.");
    if (user != current.value("user").toString() && !validUser(user))
        return message("Check the user name.", "Kullanıcı adını kontrol et.");
    if (port <= 0 || port > 65535)
        return message("The port must be between 1 and 65535.", "Port 1 ile 65535 arasında olmalı.");

    if (newAlias == alias && hostName == current.value("hostName").toString()
            && user == current.value("user").toString() && port == current.value("port").toInt())
        return {};

    const QString file = current.value("file").toString();
    QByteArray data;
    if (!readSshFile(file, maximumConfigSize, &data))
        return message("Could not read %1.", "%1 okunamadı.").arg(file);
    QStringList lines = QString::fromUtf8(data).split('\n');
    qsizetype start = 0;
    while (start < lines.size() && !hostLineNames(lines.at(start), alias)) ++start;
    if (start == lines.size())
        return message("This server is no longer in the SSH configuration.", "Bu sunucu artık SSH yapılandırmasında yok.");
    const qsizetype end = blockEnd(lines, start);
    QStringList block = lines.mid(start, end - start);
    const bool shared = hostLineHasOthers(block.first(), alias);
    if (shared && blockIncludesFiles(lines, start, end))
        return message("This server's block includes other files. Edit %1 by hand.",
                       "Bu sunucunun bloğu başka dosyaları içeriyor (Include). %1 dosyasını elle düzenle.").arg(file);
    const QString lineEnd = block.first().endsWith('\r') ? QStringLiteral("\r") : QString();
    if (shared)
        block.first() = QStringLiteral("Host ") + newAlias + lineEnd;
    else if (newAlias != alias)
        block.first() = replaceAlias(block.first(), alias, newAlias);
    // The values last changed first, so new lines end up as HostName, User, Port.
    if (port != current.value("port").toInt())
        setBlockValue(block, QStringLiteral("port"), QStringLiteral("Port"), port == 22 ? QString() : QString::number(port));
    if (user != current.value("user").toString())
        setBlockValue(block, QStringLiteral("user"), QStringLiteral("User"), user);
    bool hasHostName = false;
    for (const QString &line : std::as_const(block))
        hasHostName = hasHostName || keyword(line) == QLatin1String("hostname");
    if (hasHostName ? hostName != current.value("hostName").toString() : hostName != newAlias)
        setBlockValue(block, QStringLiteral("hostname"), QStringLiteral("HostName"), hostName);
    if (shared) {
        lines[start] = replaceAlias(lines.at(start), alias, QString());
        block << lineEnd;
        for (qsizetype i = 0; i < block.size(); ++i)
            lines.insert(start + i, block.at(i));
    } else {
        lines = lines.mid(0, start) + block + lines.mid(end);
    }
    const QString error = rewriteSshFile(file, data, lines.join('\n').toUtf8());
    loadHosts();
    return error;
}

QString SftpDirectory::removeKnownHosts(const QVariantList &hosts)
{
    QStringList names;      // as written in known_hosts
    for (const auto &value : hosts) {
        const QString host = value.toMap().value("host").toString().toLower();
        const int port = value.toMap().value("port", 22).toInt();
        if (host.isEmpty())
            continue;
        names << '[' + host + QStringLiteral("]:") + QString::number(port);
        if (port == 22)
            names << host;
    }
    const auto selected = [&names](const QString &entry) {
        if (!entry.startsWith(QLatin1String("|1|")))
            return names.contains(entry.toLower());
        const QStringList parts = entry.split('|');     // "", "1", salt, hash
        if (parts.size() != 4)
            return false;
        const QByteArray salt = QByteArray::fromBase64(parts.at(2).toLatin1());
        const QByteArray hash = QByteArray::fromBase64(parts.at(3).toLatin1());
        for (const QString &name : names)
            if (QMessageAuthenticationCode::hash(name.toUtf8(), salt, QCryptographicHash::Sha1) == hash)
                return true;
        return false;
    };
    const QString file = m_sshDirectory + QStringLiteral("/known_hosts");
    QByteArray data;
    if (!readSshFile(file, maximumKnownHostsSize, &data))
        return message("Could not read %1.", "%1 okunamadı.").arg(file);
    QStringList kept;
    for (const QString &line : QString::fromUtf8(data).split('\n')) {
        const QString trimmed = line.trimmed();
        // A revoked key must stay refused.
        if (trimmed.isEmpty() || trimmed.startsWith('#') || trimmed.startsWith(QLatin1String("@revoked"))) {
            kept << line;
            continue;
        }
        static const QRegularExpression field(QStringLiteral("^(\\s*(?:@\\S+\\s+)?)(\\S+)(.*)$"),
                                              QRegularExpression::DotMatchesEverythingOption);
        const auto match = field.match(line);
        QStringList entries = match.captured(2).split(',');
        const qsizetype before = entries.size();
        entries.removeIf(selected);
        if (entries.size() == before) {
            kept << line;
            continue;
        }
        // Exceptions alone ("!host") match nothing.
        const bool matchesAny = std::any_of(entries.cbegin(), entries.cend(),
                                            [](const QString &entry) { return !entry.startsWith('!'); });
        if (matchesAny)
            kept << match.captured(1) + entries.join(',') + match.captured(3);
    }
    const QString error = rewriteSshFile(file, data, kept.join('\n').toUtf8());
    loadHosts();
    return error;
}

void SftpDirectory::stopDiscovery()
{
    for (const auto &process : std::as_const(m_processes)) {
        if (!process) continue;
        process->disconnect();
        process->kill();
        process->deleteLater();
    }
    m_processes.clear();
    m_pendingDiscovery = 0;
}

void SftpDirectory::discover()
{
    stopDiscovery();
    m_discovered.clear();
    if (m_avahi.isEmpty()) {
        m_discovering = false;
        m_discoveryError = message("Install Avahi to find SSH servers on the local network.",
                                   "Yerel ağdaki SSH sunucularını bulmak için Avahi kurulmalı.");
        emit discoveredChanged();
        return;
    }
    m_discovering = true;
    m_discoveryError.clear();
    emit discoveredChanged();
    // -r resolve, -t stop after the cache is listed, -p parsable output.
    for (const QString &type : {QStringLiteral("_sftp-ssh._tcp"), QStringLiteral("_ssh._tcp")}) {
        auto *process = new QProcess(this);
        m_processes << process;
        ++m_pendingDiscovery;
        auto *timer = new QTimer(process);
        timer->setSingleShot(true);
        auto completed = std::make_shared<bool>(false);
        const auto done = [this, process, completed] {
            if (*completed) return;
            *completed = true;
            const QString output = QString::fromUtf8(process->readAllStandardOutput().left(1024 * 1024));
            const QString error = QString::fromLocal8Bit(process->readAllStandardError()).trimmed();
            process->deleteLater();
            m_processes.removeAll(process);
            QStringList seen;
            for (const auto &value : std::as_const(m_discovered))
                seen << value.toMap().value("host").toString().toLower() + ':' + value.toMap().value("port").toString();
            for (const QString &line : output.split('\n')) {
                // =;iface;proto;name;type;domain;hostname;address;port;txt
                const QStringList fields = line.split(';');
                if (fields.size() < 9 || fields.first() != QLatin1String("="))
                    continue;
                QString host = fields.at(6);
                if (host.endsWith('.')) host.chop(1);
                const QString address = fields.at(7);
                const int port = fields.at(8).toInt();
                if (!validHost(host) || port <= 0 || port > 65535)
                    continue;
                const QString key = host.toLower() + ':' + QString::number(port);
                if (seen.contains(key))
                    continue;
                seen << key;
                // avahi-browse -p escapes special characters as \DDD
                // (decimal), e.g. "\032" for a space and "\046" for '.'.
                QString name;
                const QString raw = fields.at(3);
                for (int i = 0; i < raw.size(); ++i) {
                    if (raw.at(i) == '\\' && i + 3 < raw.size()
                            && raw.at(i + 1).isDigit() && raw.at(i + 2).isDigit() && raw.at(i + 3).isDigit()) {
                        const int code = raw.mid(i + 1, 3).toInt();
                        if (code >= 32 && code < 256) {
                            name += QChar(code);
                            i += 3;
                            continue;
                        }
                    }
                    if (raw.at(i) == '\\' && i + 1 < raw.size()) {
                        name += raw.at(++i);
                        continue;
                    }
                    name += raw.at(i);
                }
                m_discovered.append(QVariantMap{{"name", name}, {"host", host}, {"address", address},
                                                {"port", port}, {"url", buildUrl(host, QString(), port, QString())}});
            }
            if (m_discovered.isEmpty() && !error.isEmpty() && m_discoveryError.isEmpty())
                m_discoveryError = message("Local network discovery is unavailable (is the Avahi service running?).",
                                           "Yerel ağ keşfi kullanılamıyor (Avahi servisi çalışıyor mu?).");
            if (--m_pendingDiscovery <= 0) {
                m_pendingDiscovery = 0;
                m_discovering = false;
            }
            emit discoveredChanged();
        };
        connect(process, &QProcess::finished, process, [done] { done(); });
        connect(process, &QProcess::errorOccurred, process, [done](QProcess::ProcessError failure) {
            if (failure == QProcess::FailedToStart) done();
        });
        connect(timer, &QTimer::timeout, process, [process, done] { process->kill(); done(); });
        timer->start(8000);
        process->start(m_avahi, {QStringLiteral("-r"), QStringLiteral("-t"), QStringLiteral("-p"), type});
        process->closeWriteChannel();
    }
}

QVariantMap SftpDirectory::parseTarget(const QString &text) const
{
    QVariantMap result{{"valid", false}, {"host", QString()}, {"user", QString()}, {"port", 22}, {"path", QString()}};
    QString value = text.trimmed();
    if (value.isEmpty() || value.size() > 2048 || value.contains('\n'))
        return result;
    QString user, host, path;
    int port = 22;
    if (value.contains(QLatin1String("://"))) {
        const QUrl url(value);
        if (!url.isValid() || (url.scheme() != QLatin1String("sftp") && url.scheme() != QLatin1String("ssh")
                               && url.scheme() != QLatin1String("fish"))) {
            result.insert("error", message("Use an sftp:// address or host name.", "sftp:// adresi veya sunucu adı yaz."));
            return result;
        }
        user = url.userName();
        host = url.host();
        port = url.port(22);
        path = url.path();
    } else {
        const int at = value.lastIndexOf('@');
        if (at >= 0) { user = value.left(at); value = value.mid(at + 1); }
        static const QRegularExpression v6(QStringLiteral("^\\[([^\\]]+)\\](?::(\\d+))?(/.*)?$"));
        // host[:port][/path] or scp-style host:path
        static const QRegularExpression plain(QStringLiteral("^([^:/]+)(?::(\\d+))?(?::?(/.*|~.*|[^/].*))?$"));
        if (const auto match = v6.match(value); match.hasMatch()) {
            host = match.captured(1);
            if (!match.captured(2).isEmpty()) port = match.captured(2).toInt();
            path = match.captured(3);
        } else if (const auto match = plain.match(value); match.hasMatch()) {
            host = match.captured(1);
            if (!match.captured(2).isEmpty()) port = match.captured(2).toInt();
            path = match.captured(3);
        } else {
            result.insert("error", message("Check the server address.", "Sunucu adresini kontrol et."));
            return result;
        }
    }
    // sftp:// paths are absolute: "~/x" and scp-style relative paths open the
    // home folder instead of a wrong folder from the root.
    if (!path.startsWith('/'))
        path.clear();
    if (!validHost(host)) {
        result.insert("error", message("Check the server name.", "Sunucu adını kontrol et."));
        return result;
    }
    if (!validUser(user)) {
        result.insert("error", message("Check the user name.", "Kullanıcı adını kontrol et."));
        return result;
    }
    if (port <= 0 || port > 65535) {
        result.insert("error", message("The port must be between 1 and 65535.", "Port 1 ile 65535 arasında olmalı."));
        return result;
    }
    result.insert("valid", true);
    result.insert("host", host);
    result.insert("user", user);
    result.insert("port", port);
    result.insert("path", path);
    return result;
}

QString SftpDirectory::buildUrl(const QString &host, const QString &user, int port, const QString &path) const
{
    const QString cleanHost = host.trimmed();
    const QString cleanUser = user.trimmed();
    if (!validHost(cleanHost) || !validUser(cleanUser) || port < 0 || port > 65535)
        return {};
    QUrl url;
    url.setScheme(QStringLiteral("sftp"));
    url.setHost(cleanHost);
    if (!url.isValid() || url.host().isEmpty())
        return {};
    if (!cleanUser.isEmpty())
        url.setUserName(cleanUser);
    if (port > 0 && port != 22)
        url.setPort(port);
    QString cleanPath = path.trimmed();
    if (!cleanPath.isEmpty()) {
        if (cleanPath.contains(QChar::Null) || cleanPath.contains('\n'))
            return {};
        if (!cleanPath.startsWith('/'))
            cleanPath.prepend('/');
        url.setPath(QDir::cleanPath(cleanPath));
    }
    return url.toString(QUrl::FullyEncoded);
}
