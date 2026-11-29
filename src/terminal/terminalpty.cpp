#include "terminalpty.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSocketNotifier>
#include <QStandardPaths>
#include <QTimer>

#include <cerrno>
#include <csignal>
#include <fcntl.h>
#include <pty.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include <vector>

namespace {

// Closes every descriptor above stderr in the child. Only async-signal-safe
// calls: the parent is multithreaded.
void closeInheritedDescriptors()
{
#ifdef SYS_close_range
    if (syscall(SYS_close_range, 3U, ~0U, 0U) == 0)
        return;
#endif
    for (int fd = 3; fd < 4096; ++fd)
        ::close(fd);
}

} // namespace

TerminalPty::TerminalPty(QObject *parent)
    : QObject(parent)
{
}

TerminalPty::~TerminalPty()
{
    if (m_pid > 0) {
        ::kill(pid_t(-m_pid), SIGHUP);
        closeMaster();
        int status = 0;
        for (int i = 0; i < 20; ++i) {
            if (::waitpid(pid_t(m_pid), &status, WNOHANG) != 0)
                break;
            ::usleep(5000);
            if (i == 19) {
                ::kill(pid_t(-m_pid), SIGKILL);
                ::waitpid(pid_t(m_pid), &status, 0);
            }
        }
        m_pid = -1;
    }
    closeMaster();
    if (m_pidfd >= 0)
        ::close(m_pidfd);
}

bool TerminalPty::start(const QString &program, const QStringList &arguments, const QString &workingDirectory,
                        const QStringList &environment, quint16 columns, quint16 rows)
{
    if (m_pid > 0)
        return false;

    const QString executable = program.contains(u'/') ? program : QStandardPaths::findExecutable(program);
    if (executable.isEmpty() || !QFileInfo(executable).isExecutable())
        return false;

    // Everything the child needs is prepared before fork(): after it only
    // async-signal-safe calls are allowed.
    std::vector<QByteArray> storage;
    storage.reserve(size_t(arguments.size() + environment.size() + 4));
    const QByteArray path = QFile::encodeName(executable);
    const QByteArray directory = QFile::encodeName(workingDirectory);
    const QByteArray fallbackDirectory = QFile::encodeName(QDir::homePath());

    std::vector<char *> argv;
    storage.push_back(QFile::encodeName(QFileInfo(executable).fileName()));
    argv.push_back(storage.back().data());
    for (const QString &argument : arguments) {
        storage.push_back(argument.toLocal8Bit());
        argv.push_back(storage.back().data());
    }
    argv.push_back(nullptr);

    std::vector<char *> envp;
    for (const QString &entry : environment) {
        storage.push_back(entry.toLocal8Bit());
        envp.push_back(storage.back().data());
    }
    envp.push_back(nullptr);

    struct winsize size {};
    size.ws_col = columns ? columns : 80;
    size.ws_row = rows ? rows : 24;

    int master = -1;
    const pid_t pid = ::forkpty(&master, nullptr, nullptr, &size);
    if (pid < 0)
        return false;

    if (pid == 0) {
        // --- child ---
        struct sigaction defaultAction {};
        defaultAction.sa_handler = SIG_DFL;
        for (int signal = 1; signal < NSIG; ++signal)
            ::sigaction(signal, &defaultAction, nullptr);
        sigset_t all;
        sigemptyset(&all);
        ::sigprocmask(SIG_SETMASK, &all, nullptr);

        struct termios modes {};
        if (::tcgetattr(STDIN_FILENO, &modes) == 0) {
            modes.c_iflag |= IUTF8;
            modes.c_cc[VERASE] = 0x7f;
            ::tcsetattr(STDIN_FILENO, TCSANOW, &modes);
        }

        closeInheritedDescriptors();
        if (directory.isEmpty() || ::chdir(directory.constData()) != 0)
            (void)::chdir(fallbackDirectory.constData());
        ::execve(path.constData(), argv.data(), envp.data());
        ::_exit(127);
    }

    // --- parent ---
    m_pid = pid;
    m_master = master;
    ::fcntl(m_master, F_SETFD, FD_CLOEXEC);
    ::fcntl(m_master, F_SETFL, ::fcntl(m_master, F_GETFL) | O_NONBLOCK);

    m_readNotifier = new QSocketNotifier(qintptr(m_master), QSocketNotifier::Read, this);
    connect(m_readNotifier, &QSocketNotifier::activated, this, &TerminalPty::readMaster);
    m_writeNotifier = new QSocketNotifier(qintptr(m_master), QSocketNotifier::Write, this);
    m_writeNotifier->setEnabled(false);
    connect(m_writeNotifier, &QSocketNotifier::activated, this, &TerminalPty::flushWrites);

#ifdef SYS_pidfd_open
    m_pidfd = int(syscall(SYS_pidfd_open, pid, 0));
#endif
    if (m_pidfd >= 0) {
        ::fcntl(m_pidfd, F_SETFD, FD_CLOEXEC);
        m_exitNotifier = new QSocketNotifier(qintptr(m_pidfd), QSocketNotifier::Read, this);
        connect(m_exitNotifier, &QSocketNotifier::activated, this, &TerminalPty::checkChild);
    } else {
        m_exitPoll = new QTimer(this);
        m_exitPoll->setInterval(250);
        connect(m_exitPoll, &QTimer::timeout, this, &TerminalPty::checkChild);
        m_exitPoll->start();
    }
    return true;
}

void TerminalPty::readMaster()
{
    if (m_master < 0)
        return;
    QByteArray batch;
    char buffer[65536];
    while (batch.size() < ReadBudget) {
        const ssize_t n = ::read(m_master, buffer, sizeof buffer);
        if (n > 0) {
            batch.append(buffer, qsizetype(n));
            continue;
        }
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            break;
        // EOF/EIO: every slave descriptor is closed, the session is over.
        if (!batch.isEmpty())
            Q_EMIT dataReceived(batch);
        closeMaster();
        checkChild();
        return;
    }
    if (!batch.isEmpty())
        Q_EMIT dataReceived(batch);
}

void TerminalPty::write(const QByteArray &data)
{
    if (m_master < 0 || data.isEmpty())
        return;
    m_pendingWrite.append(data);
    flushWrites();
}

void TerminalPty::flushWrites()
{
    while (m_master >= 0 && !m_pendingWrite.isEmpty()) {
        const ssize_t n = ::write(m_master, m_pendingWrite.constData(), size_t(m_pendingWrite.size()));
        if (n > 0) {
            m_pendingWrite.remove(0, qsizetype(n));
            continue;
        }
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
            break;
        m_pendingWrite.clear();
        break;
    }
    if (m_writeNotifier)
        m_writeNotifier->setEnabled(m_master >= 0 && !m_pendingWrite.isEmpty());
}

void TerminalPty::resize(quint16 columns, quint16 rows, quint32 widthPx, quint32 heightPx)
{
    if (m_master < 0 || !columns || !rows)
        return;
    struct winsize size {};
    size.ws_col = columns;
    size.ws_row = rows;
    size.ws_xpixel = quint16(qMin<quint32>(widthPx, 0xffff));
    size.ws_ypixel = quint16(qMin<quint32>(heightPx, 0xffff));
    ::ioctl(m_master, TIOCSWINSZ, &size);
}

qint64 TerminalPty::foregroundProcessGroup() const
{
    if (m_master < 0)
        return -1;
    const pid_t group = ::tcgetpgrp(m_master);
    return group > 0 ? qint64(group) : -1;
}

bool TerminalPty::shellIsForeground() const
{
    return m_pid > 0 && foregroundProcessGroup() == m_pid;
}

QString TerminalPty::foregroundWorkingDirectory() const
{
    qint64 process = foregroundProcessGroup();
    if (process <= 0)
        process = m_pid;
    if (process <= 0)
        return QString();
    return QFileInfo(QStringLiteral("/proc/%1/cwd").arg(process)).symLinkTarget();
}

void TerminalPty::terminate(int graceMs)
{
    if (m_pid <= 0)
        return;
    ::kill(pid_t(-m_pid), SIGHUP);
    const qint64 pid = m_pid;
    QTimer::singleShot(graceMs, this, [this, pid] {
        if (m_pid == pid)
            ::kill(pid_t(-pid), SIGKILL);
    });
}

void TerminalPty::checkChild()
{
    if (m_pid <= 0)
        return;
    int status = 0;
    const pid_t result = ::waitpid(pid_t(m_pid), &status, WNOHANG);
    if (result == 0)
        return;
    // ECHILD: someone else reaped it; report a plain exit.
    finish(result < 0 ? 0 : status);
}

void TerminalPty::finish(int status)
{
    m_pid = -1;
    // Deliver output the child wrote right before exiting. A background job
    // may still hold the slave open, so this is bounded rather than to EOF.
    for (int i = 0; i < 16 && m_master >= 0; ++i)
        readMaster();
    closeMaster();
    if (m_exitNotifier) {
        m_exitNotifier->setEnabled(false);
        m_exitNotifier->deleteLater();
        m_exitNotifier = nullptr;
    }
    if (m_pidfd >= 0) {
        ::close(m_pidfd);
        m_pidfd = -1;
    }
    if (m_exitPoll)
        m_exitPoll->stop();
    const bool crashed = WIFSIGNALED(status) && WTERMSIG(status) != SIGHUP;
    Q_EMIT finished(WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status), crashed);
}

void TerminalPty::closeMaster()
{
    if (m_readNotifier) {
        m_readNotifier->setEnabled(false);
        m_readNotifier->deleteLater();
        m_readNotifier = nullptr;
    }
    if (m_writeNotifier) {
        m_writeNotifier->setEnabled(false);
        m_writeNotifier->deleteLater();
        m_writeNotifier = nullptr;
    }
    if (m_master >= 0) {
        ::close(m_master);
        m_master = -1;
    }
    m_pendingWrite.clear();
}
