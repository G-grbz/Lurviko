// Embedded terminal feasibility spike: drives a real interactive bash through
// TerminalPty (forkpty) and libghostty-vt without any UI, and checks every engine
// feature the embedded terminal panel depends on.
//
//   cmake --build build --target lurviko-terminal-spike
//   ./build/lurviko-terminal-spike
//
// Exit status 0 means every check passed.

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QStringList>
#include <QTemporaryDir>
#include <QProcessEnvironment>
#include <QSet>
#include <QTimer>

#include "terminal/terminalpty.h"

#include <ghostty/vt.h>

#include <cstdio>
#include <functional>
#include <vector>

namespace {

struct Session {
    GhosttyTerminal terminal = nullptr;
    GhosttyRenderState renderState = nullptr;
    GhosttyKeyEncoder encoder = nullptr;
    TerminalPty *process = nullptr;

    QString pwd;
    int prompts = 0;
    int commandsEnded = 0;
    int lastExitCode = -1;
    int replyBytes = 0;
};

int g_failures = 0;

void check(bool ok, const QString &what, const QString &detail = QString())
{
    std::printf("[%s] %s%s\n", ok ? " OK " : "FAIL", qPrintable(what),
                detail.isEmpty() ? "" : qPrintable(QStringLiteral("  (%1)").arg(detail)));
    std::fflush(stdout);
    if (!ok)
        ++g_failures;
}

bool waitUntil(const std::function<bool()> &done, int timeoutMs)
{
    QElapsedTimer timer;
    timer.start();
    QEventLoop loop;
    QTimer tick;
    QObject::connect(&tick, &QTimer::timeout, &loop, &QEventLoop::quit);
    tick.start(10);
    while (!done()) {
        if (timer.elapsed() > timeoutMs)
            return false;
        loop.exec();
    }
    return true;
}

// --- libghostty-vt callbacks -------------------------------------------------

void onWritePty(GhosttyTerminal, void *userdata, const uint8_t *data, size_t len)
{
    auto *s = static_cast<Session *>(userdata);
    s->replyBytes += int(len);
    s->process->write(QByteArray(reinterpret_cast<const char *>(data), qsizetype(len)));
}

void onPwdChanged(GhosttyTerminal terminal, void *userdata)
{
    auto *s = static_cast<Session *>(userdata);
    GhosttyString value{};
    if (ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &value) == GHOSTTY_SUCCESS)
        s->pwd = QString::fromUtf8(reinterpret_cast<const char *>(value.ptr), qsizetype(value.len));
}

void onSemanticPrompt(GhosttyTerminal, void *userdata, const GhosttyTerminalSemanticPrompt *event)
{
    auto *s = static_cast<Session *>(userdata);
    if (event->kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_START
        && event->prompt_kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_PRIMARY)
        ++s->prompts;
    if (event->kind == GHOSTTY_SEMANTIC_PROMPT_COMMAND_END) {
        ++s->commandsEnded;
        s->lastExitCode = event->has_exit_code ? event->exit_code : -1;
    }
}

// --- input -------------------------------------------------------------------

void sendKey(Session &s, GhosttyKey key, GhosttyMods mods, uint32_t unshifted, const QByteArray &utf8)
{
    ghostty_key_encoder_set_from_terminal(s.encoder, s.terminal);
    GhosttyKeyEvent event = nullptr;
    ghostty_key_event_new(nullptr, &event);
    ghostty_key_event_set_action(event, GHOSTTY_KEY_ACTION_PRESS);
    ghostty_key_event_set_key(event, key);
    ghostty_key_event_set_mods(event, mods);
    if (unshifted)
        ghostty_key_event_set_unshifted_codepoint(event, unshifted);
    if (!utf8.isEmpty())
        ghostty_key_event_set_utf8(event, GhosttyString{reinterpret_cast<const uint8_t *>(utf8.constData()),
                                                        size_t(utf8.size())});
    uint8_t buffer[128];
    size_t written = 0;
    if (ghostty_key_encoder_encode(s.encoder, event, buffer, sizeof buffer, &written) == GHOSTTY_SUCCESS && written)
        s.process->write(QByteArray(reinterpret_cast<const char *>(buffer), qsizetype(written)));
    ghostty_key_event_free(event);
}

// Types text the way a keyboard would: one key event per character.
void typeLine(Session &s, const QString &text)
{
    for (const char32_t codepoint : text.toUcs4()) {
        const QByteArray utf8 = QString::fromUcs4(&codepoint, 1).toUtf8();
        sendKey(s, GHOSTTY_KEY_UNIDENTIFIED, 0, uint32_t(codepoint), utf8);
    }
    sendKey(s, GHOSTTY_KEY_ENTER, 0, 0, QByteArray());
}

bool runCommand(Session &s, const QString &command, int timeoutMs = 5000)
{
    const int before = s.prompts;
    typeLine(s, command);
    return waitUntil([&] { return s.prompts > before; }, timeoutMs);
}

// --- rendering ---------------------------------------------------------------

struct Cell {
    QString text;
    GhosttyColorRgb fg{};
    bool hasFg = false;
};

std::vector<std::vector<Cell>> snapshot(Session &s)
{
    ghostty_render_state_update(s.renderState, s.terminal);
    GhosttyRenderStateRowIterator rows = nullptr;
    GhosttyRenderStateRowCells cells = nullptr;
    ghostty_render_state_row_iterator_new(nullptr, &rows);
    ghostty_render_state_row_cells_new(nullptr, &cells);
    ghostty_render_state_get(s.renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rows);

    std::vector<std::vector<Cell>> grid;
    while (ghostty_render_state_row_iterator_next(rows)) {
        ghostty_render_state_row_get(rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells);
        std::vector<Cell> line;
        while (ghostty_render_state_row_cells_next(cells)) {
            Cell cell;
            uint32_t codepoints[16];
            GhosttyCodepointBuffer graphemes{codepoints, 16, 0};
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &graphemes);
            const size_t n = graphemes.len < graphemes.cap ? graphemes.len : graphemes.cap;
            for (size_t i = 0; i < n; ++i)
                cell.text += QString::fromUcs4(reinterpret_cast<const char32_t *>(&codepoints[i]), 1);
            cell.hasFg = ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                                                            &cell.fg) == GHOSTTY_SUCCESS;
            line.push_back(cell);
        }
        grid.push_back(std::move(line));
    }
    ghostty_render_state_clean(s.renderState);
    ghostty_render_state_row_cells_free(cells);
    ghostty_render_state_row_iterator_free(rows);
    return grid;
}

QStringList screenText(Session &s)
{
    QStringList lines;
    for (const auto &row : snapshot(s)) {
        QString line;
        for (const Cell &cell : row)
            line += cell.text.isEmpty() ? QStringLiteral(" ") : cell.text;
        lines << line.trimmed();
    }
    return lines;
}

bool screenContains(Session &s, const QString &needle)
{
    for (const QString &line : screenText(s))
        if (line.contains(needle))
            return true;
    return false;
}

// --- throughput --------------------------------------------------------------

void benchmark()
{
    GhosttyTerminal terminal = nullptr;
    ghostty_terminal_new(nullptr, &terminal, 160, 50);

    QByteArray chunk;
    for (int i = 0; i < 2000; ++i)
        chunk += QStringLiteral("\x1b[3%1m%2\x1b[0m drwxr-xr-x  gkhng  Belgeler/ğüşİöç 日本語 %3\r\n")
                     .arg(i % 8)
                     .arg(i, 6)
                     .arg(QString(40, QChar(u'a' + i % 26)))
                     .toUtf8();
    const qint64 target = 64LL * 1024 * 1024;
    qint64 fed = 0;
    QElapsedTimer timer;
    timer.start();
    while (fed < target) {
        ghostty_terminal_vt_write(terminal, reinterpret_cast<const uint8_t *>(chunk.constData()), size_t(chunk.size()));
        fed += chunk.size();
    }
    const double seconds = double(timer.nsecsElapsed()) / 1e9;
    std::printf("[INFO] VT throughput: %.0f MB in %.2f s = %.0f MB/s (colored UTF-8 text, 160x50, default scrollback)\n",
                double(fed) / 1048576.0, seconds, double(fed) / 1048576.0 / seconds);
    ghostty_terminal_free(terminal);
}

} // namespace

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    std::printf("[INFO] libghostty-vt runtime %s, headers %d.%d.%d\n", ghostty_version(),
                GHOSTTY_VT_VERSION_MAJOR, GHOSTTY_VT_VERSION_MINOR, GHOSTTY_VT_VERSION_PATCH);

    QTemporaryDir startDir;
    Session s;
    check(ghostty_terminal_new(nullptr, &s.terminal, 80, 24) == GHOSTTY_SUCCESS, "terminal created (80x24)");
    ghostty_render_state_new(nullptr, &s.renderState);
    ghostty_key_encoder_new(nullptr, &s.encoder);

    ghostty_terminal_set(s.terminal, GHOSTTY_TERMINAL_OPT_USERDATA, &s);
    ghostty_terminal_set(s.terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, reinterpret_cast<const void *>(&onWritePty));
    ghostty_terminal_set(s.terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, reinterpret_cast<const void *>(&onPwdChanged));
    ghostty_terminal_set(s.terminal, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT,
                         reinterpret_cast<const void *>(&onSemanticPrompt));

    // A deterministic bash with minimal shell integration: OSC 7 (cwd) and
    // OSC 133 (prompt/command boundaries). The real panel will ship proper
    // integration scripts for bash/zsh/fish.
    TerminalPty process;
    s.process = &process;
    QStringList env = QProcessEnvironment::systemEnvironment().toStringList();
    env << QStringLiteral("TERM=xterm-256color")
        << QStringLiteral("PS1=\\[\\e]133;A\\a\\]$ \\[\\e]133;B\\a\\]")
        << QStringLiteral("PS0=\\e]133;C\\a")
        << QStringLiteral("PROMPT_COMMAND=printf '\\e]133;D;%s\\a\\e]7;file://%s%s\\a' \"$?\" \"$HOSTNAME\" \"$PWD\"");
    // Later entries must win: drop inherited duplicates of what we set.
    QStringList finalEnv;
    QSet<QString> seen;
    for (auto it = env.crbegin(); it != env.crend(); ++it) {
        const QString key = it->section(u'=', 0, 0);
        if (!seen.contains(key)) {
            seen.insert(key);
            finalEnv.prepend(*it);
        }
    }

    bool exited = false;
    int exitCode = -1;
    QObject::connect(&process, &TerminalPty::dataReceived, [&](const QByteArray &data) {
        ghostty_terminal_vt_write(s.terminal, reinterpret_cast<const uint8_t *>(data.constData()), size_t(data.size()));
    });
    QObject::connect(&process, &TerminalPty::finished, [&](int code, bool) {
        exited = true;
        exitCode = code;
    });

    check(process.start(QStringLiteral("/bin/bash"),
                        {QStringLiteral("--norc"), QStringLiteral("--noprofile"), QStringLiteral("-i")},
                        startDir.path(), finalEnv, 80, 24),
          "bash started through forkpty");
    check(process.shellIsForeground(), "shell owns the terminal foreground group");

    // 1. First prompt and starting directory (OSC 133 + OSC 7)
    check(waitUntil([&] { return s.prompts >= 1; }, 5000), "first prompt reported via OSC 133");
    check(s.pwd.endsWith(QDir(startDir.path()).canonicalPath()) || s.pwd.endsWith(startDir.path()),
          "start directory reported via OSC 7", s.pwd);

    // 2. cd typed key by key -> PWD_CHANGED
    check(runCommand(s, QStringLiteral("cd /usr/share")) && s.pwd.endsWith(QStringLiteral("/usr/share")),
          "typed `cd /usr/share` -> pwd callback", s.pwd);

    // 3. Colors resolved from SGR
    runCommand(s, QStringLiteral("printf '\\e[31mRED\\e[0m \\e[38;2;255;128;0mORANGE\\e[0m\\n'"));
    bool red = false, orange = false;
    GhosttyColorRgb redValue{};
    for (const auto &row : snapshot(s)) {
        for (size_t x = 0; x + 2 < row.size(); ++x) {
            if (row[x].text == u"R" && row[x + 1].text == u"E" && row[x + 2].text == u"D" && row[x].hasFg)
                redValue = row[x].fg, red = row[x].fg.r > row[x].fg.g + 60 && row[x].fg.r > row[x].fg.b + 60;
            if (row[x].text == u"O" && row[x + 1].text == u"R" && row[x].hasFg)
                orange = row[x].fg.r == 255 && row[x].fg.g == 128 && row[x].fg.b == 0;
        }
    }
    check(red, "SGR 31 resolved to a red RGB through the palette",
          QStringLiteral("#%1%2%3").arg(redValue.r, 2, 16, QChar(u'0')).arg(redValue.g, 2, 16, QChar(u'0'))
              .arg(redValue.b, 2, 16, QChar(u'0')));
    check(orange, "24-bit SGR color resolved exactly");
    check(s.commandsEnded >= 2 && s.lastExitCode == 0, "command end + exit code via OSC 133;D",
          QString::number(s.lastExitCode));

    // 4. UTF-8, Turkish characters, CJK and emoji
    runCommand(s, QStringLiteral("echo 'ğüşİöç 日本 👍'"));
    check(screenContains(s, QStringLiteral("ğüşİöç")), "Turkish characters rendered");
    {
        bool wide = false;
        for (const auto &row : snapshot(s))
            for (size_t x = 0; x + 1 < row.size(); ++x)
                if (row[x].text == u"日" && row[x + 1].text.isEmpty())
                    wide = true;
        check(wide, "CJK glyph occupies two cells");
    }
    check(screenContains(s, QStringLiteral("👍")), "emoji grapheme rendered");

    // 5. Resize: PTY (SIGWINCH) + engine
    process.resize(100, 30, 900, 540);
    ghostty_terminal_resize(s.terminal, 100, 30, 9, 18);
    runCommand(s, QStringLiteral("stty size"));
    check(screenContains(s, QStringLiteral("30 100")), "resize reached the shell (stty size = 30 100)");

    // 6. Ctrl+C interrupts a running command
    const int prompts = s.prompts;
    typeLine(s, QStringLiteral("sleep 30"));
    waitUntil([] { return false; }, 300);
    sendKey(s, GHOSTTY_KEY_C, GHOSTTY_MODS_CTRL, 'c', QByteArray());
    check(waitUntil([&] { return s.prompts > prompts; }, 3000) && s.lastExitCode == 130,
          "Ctrl+C via key encoder interrupted `sleep` (exit 130)", QString::number(s.lastExitCode));

    // 7. Terminal query replies are written back to the PTY (DA1)
    // The shell itself asks (ESC [ c) and reads the reply from its stdin.
    const int replies = s.replyBytes;
    runCommand(s, QStringLiteral("read -rs -t 2 -d c -p $'\\e[c' DA; echo \"DA=${DA#*[}\""));
    check(s.replyBytes > replies && screenContains(s, QStringLiteral("DA=?")),
          "device attributes query answered back to the program (DA1 round trip)");

    // 8. Alternate screen (full-screen programs like less/htop)
    typeLine(s, QStringLiteral("printf '\\e[?1049h%s' ALT''SCREEN; sleep 1; printf '\\e[?1049l'"));
    const auto activeScreen = [&] {
        GhosttyTerminalScreen screen{};
        ghostty_terminal_get(s.terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
        return screen;
    };
    check(waitUntil([&] { return activeScreen() == GHOSTTY_TERMINAL_SCREEN_ALTERNATE; }, 3000)
              && screenContains(s, QStringLiteral("ALTSCREEN")),
          "program switched to the alternate screen");
    check(waitUntil([&] { return activeScreen() == GHOSTTY_TERMINAL_SCREEN_PRIMARY; }, 3000)
              && !screenContains(s, QStringLiteral("ALTSCREEN")),
          "alternate screen restored the main screen");
    waitUntil([&] { return false; }, 200);

    // 9. Clean shutdown
    typeLine(s, QStringLiteral("exit"));
    check(waitUntil([&] { return exited; }, 3000) && exitCode == 0, "shell exited cleanly (pidfd/waitpid)",
          QStringLiteral("exit code %1").arg(exitCode));
    QObject::disconnect(&process, nullptr, nullptr, nullptr);

    std::printf("\n--- final screen ---\n");
    for (const QString &line : screenText(s))
        if (!line.isEmpty())
            std::printf("%s\n", qPrintable(line));
    std::printf("--------------------\n");

    benchmark();

    ghostty_key_encoder_free(s.encoder);
    ghostty_render_state_free(s.renderState);
    ghostty_terminal_free(s.terminal);

    std::printf("\n%s (%d failure%s)\n", g_failures ? "SPIKE FAILED" : "SPIKE PASSED", g_failures,
                g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
