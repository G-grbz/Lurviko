#pragma once

#include <QByteArray>
#include <QObject>
#include <QString>
#include <QStringList>

class QSocketNotifier;
class QTimer;

// Pseudo-terminal child process built directly on glibc's forkpty(), so the
// embedded terminal needs no extra runtime library. The master side is read
// through a QSocketNotifier on the GUI thread; the child's exit is detected
// with a pidfd (Linux 5.3+) or a slow waitpid() poll as a fallback.
class TerminalPty : public QObject
{
    Q_OBJECT

public:
    explicit TerminalPty(QObject *parent = nullptr);
    ~TerminalPty() override;

    // `environment` is a complete "KEY=value" list for the child.
    bool start(const QString &program, const QStringList &arguments, const QString &workingDirectory,
               const QStringList &environment, quint16 columns, quint16 rows);

    bool isRunning() const { return m_pid > 0; }
    qint64 pid() const { return m_pid; }

    void write(const QByteArray &data);
    void resize(quint16 columns, quint16 rows, quint32 widthPx = 0, quint32 heightPx = 0);

    // Process group currently owning the terminal; equals pid() when the shell
    // itself is in the foreground (nothing else is running).
    qint64 foregroundProcessGroup() const;
    bool shellIsForeground() const;

    // Current directory of the foreground process (/proc/<pid>/cwd).
    QString foregroundWorkingDirectory() const;

    // Sends SIGHUP to the whole session, then SIGKILL after `graceMs`.
    void terminate(int graceMs = 1500);

    // Bytes read per notifier activation before yielding to the event loop,
    // so `cat hugefile` cannot freeze the UI.
    static constexpr int ReadBudget = 256 * 1024;

Q_SIGNALS:
    void dataReceived(const QByteArray &data);
    void finished(int exitCode, bool crashed);

private:
    void readMaster();
    void flushWrites();
    void checkChild();
    void closeMaster();
    void finish(int status);

    int m_master = -1;
    int m_pidfd = -1;
    qint64 m_pid = -1;
    QSocketNotifier *m_readNotifier = nullptr;
    QSocketNotifier *m_writeNotifier = nullptr;
    QSocketNotifier *m_exitNotifier = nullptr;
    QTimer *m_exitPoll = nullptr;
    QTimer *m_drainTimer = nullptr;
    QByteArray m_pendingWrite;
};
