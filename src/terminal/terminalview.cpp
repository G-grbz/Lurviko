#include "terminalview.h"

#include "terminalpty.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QCursor>
#include <QDesktopServices>
#include <QRegularExpression>
#include <QDir>
#include <QFileInfo>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QInputMethodEvent>
#include <QKeyEvent>
#include <QKeySequence>
#include <QPainter>
#include <QPainterPath>
#include <QProcessEnvironment>
#include <QSet>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <QtMath>

#include <pwd.h>
#include <unistd.h>

#include <climits>

#include <vector>

namespace {

constexpr quint64 RepeatClickIntervalNs = 400'000'000ULL;

QColor toColor(const GhosttyColorRgb &rgb)
{
    return QColor(rgb.r, rgb.g, rgb.b);
}

GhosttyColorRgb toRgb(const QColor &color)
{
    return GhosttyColorRgb{uint8_t(color.red()), uint8_t(color.green()), uint8_t(color.blue())};
}

QString userShell()
{
    const QString fromEnvironment = qEnvironmentVariable("SHELL");
    if (!fromEnvironment.isEmpty() && QFileInfo(fromEnvironment).isExecutable())
        return fromEnvironment;
    if (const passwd *entry = ::getpwuid(::getuid()); entry && entry->pw_shell && *entry->pw_shell) {
        const QString fromPasswd = QString::fromLocal8Bit(entry->pw_shell);
        if (QFileInfo(fromPasswd).isExecutable())
            return fromPasswd;
    }
    for (const char *candidate : {"/bin/bash", "/usr/bin/bash", "/bin/sh"})
        if (QFileInfo(QString::fromLatin1(candidate)).isExecutable())
            return QString::fromLatin1(candidate);
    return QStringLiteral("/bin/sh");
}

QStringList shellEnvironment()
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    for (const char *name : {"LINES", "COLUMNS", "TERMCAP", "VTE_VERSION", "KONSOLE_VERSION", "KONSOLE_DBUS_SESSION",
                             "KONSOLE_DBUS_WINDOW", "KONSOLE_DBUS_SERVICE", "WINDOWID", "GHOSTTY_RESOURCES_DIR"})
        env.remove(QString::fromLatin1(name));
    env.insert(QStringLiteral("TERM"), QStringLiteral("xterm-256color"));
    env.insert(QStringLiteral("COLORTERM"), QStringLiteral("truecolor"));
    env.insert(QStringLiteral("TERM_PROGRAM"), QStringLiteral("Lurviko"));
    env.insert(QStringLiteral("TERM_PROGRAM_VERSION"), QCoreApplication::applicationVersion());
    env.insert(QStringLiteral("LURVIKO_TERMINAL"), QStringLiteral("1"));
    return env.toStringList();
}

// 16 ANSI colors readable on a light background (GNOME palette); dark
// backgrounds keep libghostty-vt's built-in palette.
constexpr GhosttyColorRgb LightAnsi[16] = {
    {0x2e, 0x34, 0x36}, {0xc0, 0x1c, 0x28}, {0x26, 0xa2, 0x69}, {0xa2, 0x73, 0x4c},
    {0x12, 0x48, 0x8b}, {0xa3, 0x47, 0xba}, {0x2a, 0xa1, 0xb3}, {0x9a, 0x99, 0x96},
    {0x5e, 0x5c, 0x64}, {0xf6, 0x61, 0x51}, {0x33, 0xd1, 0x7a}, {0xc6, 0x8f, 0x00},
    {0x2a, 0x7b, 0xde}, {0xc0, 0x61, 0xcb}, {0x1f, 0x9e, 0xb3}, {0x3d, 0x38, 0x46},
};

GhosttyKey mapKey(int key, bool keypad)
{
    if (keypad) {
        if (key >= Qt::Key_0 && key <= Qt::Key_9)
            return GhosttyKey(GHOSTTY_KEY_NUMPAD_0 + (key - Qt::Key_0));
        switch (key) {
        case Qt::Key_Plus: return GHOSTTY_KEY_NUMPAD_ADD;
        case Qt::Key_Minus: return GHOSTTY_KEY_NUMPAD_SUBTRACT;
        case Qt::Key_Asterisk: return GHOSTTY_KEY_NUMPAD_MULTIPLY;
        case Qt::Key_Slash: return GHOSTTY_KEY_NUMPAD_DIVIDE;
        case Qt::Key_Period: return GHOSTTY_KEY_NUMPAD_DECIMAL;
        case Qt::Key_Comma: return GHOSTTY_KEY_NUMPAD_COMMA;
        case Qt::Key_Enter: return GHOSTTY_KEY_NUMPAD_ENTER;
        case Qt::Key_Equal: return GHOSTTY_KEY_NUMPAD_EQUAL;
        case Qt::Key_Up: return GHOSTTY_KEY_NUMPAD_UP;
        case Qt::Key_Down: return GHOSTTY_KEY_NUMPAD_DOWN;
        case Qt::Key_Left: return GHOSTTY_KEY_NUMPAD_LEFT;
        case Qt::Key_Right: return GHOSTTY_KEY_NUMPAD_RIGHT;
        case Qt::Key_Home: return GHOSTTY_KEY_NUMPAD_HOME;
        case Qt::Key_End: return GHOSTTY_KEY_NUMPAD_END;
        case Qt::Key_PageUp: return GHOSTTY_KEY_NUMPAD_PAGE_UP;
        case Qt::Key_PageDown: return GHOSTTY_KEY_NUMPAD_PAGE_DOWN;
        case Qt::Key_Insert: return GHOSTTY_KEY_NUMPAD_INSERT;
        case Qt::Key_Delete: return GHOSTTY_KEY_NUMPAD_DELETE;
        case Qt::Key_Clear: return GHOSTTY_KEY_NUMPAD_BEGIN;
        default: break;
        }
    }
    if (key >= Qt::Key_A && key <= Qt::Key_Z)
        return GhosttyKey(GHOSTTY_KEY_A + (key - Qt::Key_A));
    if (key >= Qt::Key_0 && key <= Qt::Key_9)
        return GhosttyKey(GHOSTTY_KEY_DIGIT_0 + (key - Qt::Key_0));
    if (key >= Qt::Key_F1 && key <= Qt::Key_F24)
        return GhosttyKey(GHOSTTY_KEY_F1 + (key - Qt::Key_F1));
    switch (key) {
    case Qt::Key_Escape: return GHOSTTY_KEY_ESCAPE;
    case Qt::Key_Tab:
    case Qt::Key_Backtab: return GHOSTTY_KEY_TAB;
    case Qt::Key_Backspace: return GHOSTTY_KEY_BACKSPACE;
    case Qt::Key_Return:
    case Qt::Key_Enter: return GHOSTTY_KEY_ENTER;
    case Qt::Key_Insert: return GHOSTTY_KEY_INSERT;
    case Qt::Key_Delete: return GHOSTTY_KEY_DELETE;
    case Qt::Key_Pause: return GHOSTTY_KEY_PAUSE;
    case Qt::Key_Print: return GHOSTTY_KEY_PRINT_SCREEN;
    case Qt::Key_Home: return GHOSTTY_KEY_HOME;
    case Qt::Key_End: return GHOSTTY_KEY_END;
    case Qt::Key_Left: return GHOSTTY_KEY_ARROW_LEFT;
    case Qt::Key_Up: return GHOSTTY_KEY_ARROW_UP;
    case Qt::Key_Right: return GHOSTTY_KEY_ARROW_RIGHT;
    case Qt::Key_Down: return GHOSTTY_KEY_ARROW_DOWN;
    case Qt::Key_PageUp: return GHOSTTY_KEY_PAGE_UP;
    case Qt::Key_PageDown: return GHOSTTY_KEY_PAGE_DOWN;
    case Qt::Key_Space: return GHOSTTY_KEY_SPACE;
    case Qt::Key_Minus: return GHOSTTY_KEY_MINUS;
    case Qt::Key_Equal: return GHOSTTY_KEY_EQUAL;
    case Qt::Key_BracketLeft: return GHOSTTY_KEY_BRACKET_LEFT;
    case Qt::Key_BracketRight: return GHOSTTY_KEY_BRACKET_RIGHT;
    case Qt::Key_Backslash: return GHOSTTY_KEY_BACKSLASH;
    case Qt::Key_Semicolon: return GHOSTTY_KEY_SEMICOLON;
    case Qt::Key_Apostrophe: return GHOSTTY_KEY_QUOTE;
    case Qt::Key_QuoteLeft: return GHOSTTY_KEY_BACKQUOTE;
    case Qt::Key_Comma: return GHOSTTY_KEY_COMMA;
    case Qt::Key_Period: return GHOSTTY_KEY_PERIOD;
    case Qt::Key_Slash: return GHOSTTY_KEY_SLASH;
    case Qt::Key_Menu: return GHOSTTY_KEY_CONTEXT_MENU;
    case Qt::Key_CapsLock: return GHOSTTY_KEY_CAPS_LOCK;
    case Qt::Key_NumLock: return GHOSTTY_KEY_NUM_LOCK;
    case Qt::Key_ScrollLock: return GHOSTTY_KEY_SCROLL_LOCK;
    case Qt::Key_Shift: return GHOSTTY_KEY_SHIFT_LEFT;
    case Qt::Key_Control: return GHOSTTY_KEY_CONTROL_LEFT;
    case Qt::Key_Alt: return GHOSTTY_KEY_ALT_LEFT;
    case Qt::Key_Meta:
    case Qt::Key_Super_L: return GHOSTTY_KEY_META_LEFT;
    case Qt::Key_Super_R: return GHOSTTY_KEY_META_RIGHT;
    default: return GHOSTTY_KEY_UNIDENTIFIED;
    }
}

// US-layout base character of a physical key: what the key types without
// modifiers. Needed for Ctrl/Alt combinations and the Kitty protocol.
uint32_t unshiftedCodepoint(int key, const QString &text)
{
    if (key >= Qt::Key_A && key <= Qt::Key_Z)
        return uint32_t('a' + (key - Qt::Key_A));
    if (key >= Qt::Key_0 && key <= Qt::Key_9)
        return uint32_t('0' + (key - Qt::Key_0));
    switch (key) {
    case Qt::Key_Space: return ' ';
    case Qt::Key_Minus: return '-';
    case Qt::Key_Equal: return '=';
    case Qt::Key_BracketLeft: return '[';
    case Qt::Key_BracketRight: return ']';
    case Qt::Key_Backslash: return '\\';
    case Qt::Key_Semicolon: return ';';
    case Qt::Key_Apostrophe: return '\'';
    case Qt::Key_QuoteLeft: return '`';
    case Qt::Key_Comma: return ',';
    case Qt::Key_Period: return '.';
    case Qt::Key_Slash: return '/';
    default: break;
    }
    const QList<uint> codepoints = text.toUcs4();
    if (codepoints.size() == 1 && codepoints.first() >= 0x20 && codepoints.first() != 0x7f)
        return uint32_t(QChar::toLower(char32_t(codepoints.first())));
    return 0;
}

GhosttyMods toMods(Qt::KeyboardModifiers modifiers)
{
    GhosttyMods mods = 0;
    if (modifiers & Qt::ShiftModifier)
        mods |= GHOSTTY_MODS_SHIFT;
    if (modifiers & Qt::ControlModifier)
        mods |= GHOSTTY_MODS_CTRL;
    if (modifiers & Qt::AltModifier)
        mods |= GHOSTTY_MODS_ALT;
    if (modifiers & Qt::MetaModifier)
        mods |= GHOSTTY_MODS_SUPER;
    return mods;
}

bool isPrintable(const QString &text)
{
    if (text.isEmpty())
        return false;
    for (const QChar ch : text)
        if (ch.unicode() < 0x20 || ch.unicode() == 0x7f)
            return false;
    return true;
}

// Qt has no wheel buttons; these private values stand for X11 buttons 4/5.
constexpr Qt::MouseButton WheelUp = Qt::ExtraButton20;
constexpr Qt::MouseButton WheelDown = Qt::ExtraButton21;

GhosttyMouseButton toMouseButton(Qt::MouseButton button)
{
    switch (button) {
    case WheelUp: return GHOSTTY_MOUSE_BUTTON_FOUR;
    case WheelDown: return GHOSTTY_MOUSE_BUTTON_FIVE;
    case Qt::LeftButton: return GHOSTTY_MOUSE_BUTTON_LEFT;
    case Qt::RightButton: return GHOSTTY_MOUSE_BUTTON_RIGHT;
    case Qt::MiddleButton: return GHOSTTY_MOUSE_BUTTON_MIDDLE;
    case Qt::BackButton: return GHOSTTY_MOUSE_BUTTON_EIGHT;
    case Qt::ForwardButton: return GHOSTTY_MOUSE_BUTTON_NINE;
    default: return GHOSTTY_MOUSE_BUTTON_UNKNOWN;
    }
}

// Box-drawing and block characters are drawn as geometry so lines meet
// seamlessly across cells, whatever the font's glyph metrics are.
// Arms: up, right, down, left; 1 = light, 2 = heavy, 3 = double.
struct BoxArms {
    char32_t codepoint;
    uint8_t up, right, down, left;
};

constexpr BoxArms BoxTable[] = {
    {0x2500, 0, 1, 0, 1}, {0x2501, 0, 2, 0, 2}, {0x2502, 1, 0, 1, 0}, {0x2503, 2, 0, 2, 0},
    {0x250C, 0, 1, 1, 0}, {0x250F, 0, 2, 2, 0}, {0x2510, 0, 0, 1, 1}, {0x2513, 0, 0, 2, 2},
    {0x2514, 1, 1, 0, 0}, {0x2517, 2, 2, 0, 0}, {0x2518, 1, 0, 0, 1}, {0x251B, 2, 0, 0, 2},
    {0x251C, 1, 1, 1, 0}, {0x2523, 2, 2, 2, 0}, {0x2524, 1, 0, 1, 1}, {0x252B, 2, 0, 2, 2},
    {0x252C, 0, 1, 1, 1}, {0x2533, 0, 2, 2, 2}, {0x2534, 1, 1, 0, 1}, {0x253B, 2, 2, 0, 2},
    {0x253C, 1, 1, 1, 1}, {0x254B, 2, 2, 2, 2},
    {0x2550, 0, 3, 0, 3}, {0x2551, 3, 0, 3, 0}, {0x2554, 0, 3, 3, 0}, {0x2557, 0, 0, 3, 3},
    {0x255A, 3, 3, 0, 0}, {0x255D, 3, 0, 0, 3}, {0x2560, 3, 3, 3, 0}, {0x2563, 3, 0, 3, 3},
    {0x2566, 0, 3, 3, 3}, {0x2569, 3, 3, 0, 3}, {0x256C, 3, 3, 3, 3},
    {0x256D, 0, 1, 1, 0}, {0x256E, 0, 0, 1, 1}, {0x256F, 1, 0, 0, 1}, {0x2570, 1, 1, 0, 0},
    {0x2574, 0, 0, 0, 1}, {0x2575, 1, 0, 0, 0}, {0x2576, 0, 1, 0, 0}, {0x2577, 0, 0, 1, 0},
};

bool drawBoxCharacter(QPainter *painter, const QRect &cell, char32_t cp, const QColor &color)
{
    if (cp >= 0x2580 && cp <= 0x2593) {
        QRect block;
        qreal alpha = 1.0;
        if (cp >= 0x2581 && cp <= 0x2587) { // lower 1/8 .. 7/8
            const int h = qRound(cell.height() * int(cp - 0x2580) / 8.0);
            block = QRect(cell.left(), cell.top() + cell.height() - h, cell.width(), h);
        } else if (cp >= 0x2589 && cp <= 0x258F) { // left 7/8 .. 1/8
            block = QRect(cell.left(), cell.top(), qRound(cell.width() * int(0x2590 - cp) / 8.0), cell.height());
        }
        switch (block.isNull() ? cp : char32_t(0)) {
        case 0: break;
        case 0x2580: block = QRect(cell.left(), cell.top(), cell.width(), cell.height() / 2); break;
        case 0x2584: block = QRect(cell.left(), cell.top() + cell.height() / 2, cell.width(), cell.height() - cell.height() / 2); break;
        case 0x2588: block = cell; break;
        case 0x258C: block = QRect(cell.left(), cell.top(), cell.width() / 2, cell.height()); break;
        case 0x2590: block = QRect(cell.left() + cell.width() / 2, cell.top(), cell.width() - cell.width() / 2, cell.height()); break;
        case 0x2591: block = cell; alpha = 0.25; break;
        case 0x2592: block = cell; alpha = 0.5; break;
        case 0x2593: block = cell; alpha = 0.75; break;
        default: return false;
        }
        QColor fill = color;
        fill.setAlphaF(float(color.alphaF() * alpha));
        painter->fillRect(block, fill);
        return true;
    }
    const BoxArms *arms = nullptr;
    for (const BoxArms &entry : BoxTable)
        if (entry.codepoint == cp)
            arms = &entry;
    if (!arms)
        return false;

    const int light = qMax(1, qRound(cell.height() / 16.0));
    const int cx = cell.left() + cell.width() / 2;
    const int cy = cell.top() + cell.height() / 2;

    // All-double characters (═║╔╗╚╝╠╣╦╩╬): two parallel strokes per arm,
    // with gaps where another arm enters so the junctions read cleanly.
    if ((arms->up | arms->right | arms->down | arms->left) == 3) {
        const int g = light + 1;
        const int L = cell.left(), R = cell.left() + cell.width();
        const int T = cell.top(), B = cell.top() + cell.height();
        const auto hline = [&](int y, int x0, int x1) {
            if (x1 > x0)
                painter->fillRect(QRect(x0, y - light / 2, x1 - x0, light), color);
        };
        const auto vline = [&](int x, int y0, int y1) {
            if (y1 > y0)
                painter->fillRect(QRect(x - light / 2, y0, light, y1 - y0), color);
        };
        const bool up = arms->up, down = arms->down, left = arms->left, right = arms->right;
        const auto horizontalPair = [&](int y, bool sideArm, bool otherArm) {
            if (left && right) {
                if (sideArm) {
                    hline(y, L, cx - g + light);
                    hline(y, cx + g, R);
                } else {
                    hline(y, L, R);
                }
            } else if (left) {
                hline(y, L, sideArm ? cx - g + light : (otherArm ? cx + g + light : cx));
            } else if (right) {
                hline(y, sideArm ? cx + g : (otherArm ? cx - g : cx), R);
            }
        };
        const auto verticalPair = [&](int x, bool sideArm, bool otherArm) {
            if (up && down) {
                if (sideArm) {
                    vline(x, T, cy - g + light);
                    vline(x, cy + g, B);
                } else {
                    vline(x, T, B);
                }
            } else if (up) {
                vline(x, T, sideArm ? cy - g + light : (otherArm ? cy + g + light : cy));
            } else if (down) {
                vline(x, sideArm ? cy + g : (otherArm ? cy - g : cy), B);
            }
        };
        horizontalPair(cy - g, up, down);   // upper stroke meets arms going up
        horizontalPair(cy + g, down, up);   // lower stroke meets arms going down
        verticalPair(cx - g, left, right);  // left stroke meets arms going left
        verticalPair(cx + g, right, left);  // right stroke meets arms going right
        return true;
    }
    const auto horizontal = [&](int x0, int x1, uint8_t weight) {
        if (weight == 3) {
            painter->fillRect(QRect(x0, cy - light - light / 2 - 1, x1 - x0, light), color);
            painter->fillRect(QRect(x0, cy + light / 2 + 1, x1 - x0, light), color);
        } else {
            const int t = weight == 2 ? light * 2 : light;
            painter->fillRect(QRect(x0, cy - t / 2, x1 - x0, t), color);
        }
    };
    const auto vertical = [&](int y0, int y1, uint8_t weight) {
        if (weight == 3) {
            painter->fillRect(QRect(cx - light - light / 2 - 1, y0, light, y1 - y0), color);
            painter->fillRect(QRect(cx + light / 2 + 1, y0, light, y1 - y0), color);
        } else {
            const int t = weight == 2 ? light * 2 : light;
            painter->fillRect(QRect(cx - t / 2, y0, t, y1 - y0), color);
        }
    };
    // An arm without an opposite arm stops exactly at the far edge of the
    // perpendicular line, so corners close without gaps or overhangs.
    const auto halfWidth = [light](uint8_t weight, bool farSide) {
        switch (weight) {
        case 1: return farSide ? light - light / 2 : light / 2;
        case 2: return light;
        case 3: return farSide ? light / 2 + 1 + light : light + light / 2 + 1;
        default: return 0;
        }
    };
    const uint8_t across = qMax(arms->up, arms->down);
    const uint8_t along = qMax(arms->left, arms->right);
    if (arms->left)
        horizontal(cell.left(), arms->right ? cx : cx + halfWidth(across, true), arms->left);
    if (arms->right)
        horizontal(arms->left ? cx : cx - halfWidth(across, false), cell.left() + cell.width(), arms->right);
    if (arms->up)
        vertical(cell.top(), arms->down ? cy : cy + halfWidth(along, true), arms->up);
    if (arms->down)
        vertical(arms->up ? cy : cy - halfWidth(along, false), cell.top() + cell.height(), arms->down);
    return true;
}

struct DrawCell {
    QString text;
    QColor fg;
    QColor bg;
    bool hasBg = false;
    bool bold = false;
    bool italic = false;
    bool faint = false;
    bool invisible = false;
    bool strike = false;
    bool overline = false;
    bool ascii = true;
    int underline = GHOSTTY_SGR_UNDERLINE_NONE;
    QColor underlineColor;
    GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
};

} // namespace

TerminalView::TerminalView(QQuickItem *parent)
    : QQuickPaintedItem(parent)
{
    setFlag(ItemAcceptsInputMethod, true);
    setFlag(ItemIsFocusScope, false);
    setActiveFocusOnTab(true);
    setAcceptedMouseButtons(Qt::AllButtons);
    setAcceptHoverEvents(true); // Ctrl+hover link detection
    setOpaquePainting(true);
    setAntialiasing(false);
    setCursor(QCursor(Qt::IBeamCursor));

    m_font = QFontDatabase::systemFont(QFontDatabase::FixedFont);
    m_clock.start();

    m_blinkTimer = new QTimer(this);
    m_blinkTimer->setInterval(600);
    connect(m_blinkTimer, &QTimer::timeout, this, [this] {
        m_cursorBlinkOn = !m_cursorBlinkOn;
        m_cursorDirty = true; // only the cursor's row is repainted
        schedulePolish();
    });

    m_autoscrollTimer = new QTimer(this);
    m_autoscrollTimer->setInterval(40);
    connect(m_autoscrollTimer, &QTimer::timeout, this, &TerminalView::autoscrollTick);

    m_directoryTimer = new QTimer(this);
    m_directoryTimer->setSingleShot(true);
    m_directoryTimer->setInterval(200);
    connect(m_directoryTimer, &QTimer::timeout, this, [this] {
        refreshWorkingDirectory();
        refreshShellIdle();
    });

    // Streaming output is drawn at most every FrameIntervalMs; the first
    // chunk after a pause (typing echo) is drawn at once.
    m_frameTimer = new QTimer(this);
    m_frameTimer->setSingleShot(true);
    m_frameTimer->setTimerType(Qt::PreciseTimer);
    connect(m_frameTimer, &QTimer::timeout, this, &TerminalView::schedulePolish);

    // Programs may set the title many times per second; the tab bar only
    // needs the last one.
    m_titleTimer = new QTimer(this);
    m_titleTimer->setSingleShot(true);
    m_titleTimer->setInterval(50);
    connect(m_titleTimer, &QTimer::timeout, this, &TerminalView::emitTitle);

    // Searches through a long scrollback continue in small steps from the
    // event loop instead of only when output or a key arrives.
    m_searchTimer = new QTimer(this);
    m_searchTimer->setSingleShot(true);
    m_searchTimer->setInterval(0);
    connect(m_searchTimer, &QTimer::timeout, this, &TerminalView::refreshSearch);

    createEngine();
    updateMetrics();
}

TerminalView::~TerminalView()
{
    delete m_pty; // hangs up the shell before the engine goes away
    m_pty = nullptr;
    ghostty_search_free(m_search);
    ghostty_render_state_free(m_hitState);
    ghostty_selection_gesture_free(m_gesture, m_terminal);
    ghostty_mouse_event_free(m_mouseEvent);
    ghostty_mouse_encoder_free(m_mouseEncoder);
    ghostty_key_event_free(m_keyEvent);
    ghostty_key_encoder_free(m_keyEncoder);
    ghostty_render_state_row_cells_free(m_rowCells);
    ghostty_render_state_row_iterator_free(m_rowIterator);
    ghostty_render_state_free(m_renderState);
    ghostty_terminal_free(m_terminal);
}

// --- engine -------------------------------------------------------------------

void TerminalView::createEngine()
{
    ghostty_terminal_new(nullptr, &m_terminal, 80, 24);
    ghostty_render_state_new(nullptr, &m_renderState);
    ghostty_render_state_new(nullptr, &m_hitState);
    ghostty_render_state_row_iterator_new(nullptr, &m_rowIterator);
    ghostty_render_state_row_cells_new(nullptr, &m_rowCells);
    ghostty_key_encoder_new(nullptr, &m_keyEncoder);
    ghostty_key_event_new(nullptr, &m_keyEvent);
    ghostty_mouse_encoder_new(nullptr, &m_mouseEncoder);
    ghostty_mouse_event_new(nullptr, &m_mouseEvent);
    ghostty_selection_gesture_new(nullptr, &m_gesture);

    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_USERDATA, this);
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, reinterpret_cast<const void *>(&writePtyCallback));
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_BELL, reinterpret_cast<const void *>(&bellCallback));
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, reinterpret_cast<const void *>(&titleCallback));
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, reinterpret_cast<const void *>(&pwdCallback));
    // The byte limit defaults to ~10 KB, which libghostty rounds up to a
    // single page: only a few hundred lines would survive. The line limit
    // is the user's setting, so the byte limit is lifted.
    const size_t unlimitedBytes = SIZE_MAX;
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &unlimitedBytes);
    const size_t scrollbackLines = size_t(m_scrollbackLines);
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &scrollbackLines);
    applyColors();
}

void TerminalView::writePtyCallback(GhosttyTerminal, void *userdata, const uint8_t *data, size_t len)
{
    static_cast<TerminalView *>(userdata)->writeToPty(
        QByteArray(reinterpret_cast<const char *>(data), qsizetype(len)));
}

void TerminalView::bellCallback(GhosttyTerminal, void *userdata)
{
    Q_EMIT static_cast<TerminalView *>(userdata)->bell();
}

void TerminalView::titleCallback(GhosttyTerminal terminal, void *userdata)
{
    Q_UNUSED(terminal);
    auto *self = static_cast<TerminalView *>(userdata);
    if (!self->m_titleTimer->isActive())
        self->m_titleTimer->start();
}

void TerminalView::emitTitle()
{
    GhosttyString value{};
    if (!m_terminal || ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_TITLE, &value) != GHOSTTY_SUCCESS)
        return;
    const QString title = QString::fromUtf8(reinterpret_cast<const char *>(value.ptr), qsizetype(value.len));
    if (title != m_title) {
        m_title = title;
        Q_EMIT titleChanged();
    }
}

void TerminalView::pwdCallback(GhosttyTerminal, void *userdata)
{
    // OSC 7 may come from a remote host over ssh, so the local truth is read
    // from /proc instead; the escape only tells us *when* to look.
    static_cast<TerminalView *>(userdata)->m_directoryTimer->start(0);
}

void TerminalView::applyColors()
{
    if (!m_terminal)
        return;
    const GhosttyColorRgb fg = toRgb(m_foreground);
    const GhosttyColorRgb bg = toRgb(m_background);
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg);
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg);
    if (m_cursor.isValid()) {
        const GhosttyColorRgb cursor = toRgb(m_cursor);
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor);
    } else {
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, nullptr);
    }

    // A scheme's own 16 colors win; otherwise pick readable defaults for
    // the background's brightness.
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, nullptr);
    const bool custom = m_ansiPalette.size() >= 16;
    if (custom || m_background.lightnessF() > 0.5) {
        GhosttyColorRgb palette[256];
        ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, &palette);
        for (int i = 0; i < 16; ++i) {
            const QColor color = custom ? QColor(m_ansiPalette.at(i).toString()) : QColor();
            palette[i] = color.isValid() ? toRgb(color) : LightAnsi[i];
        }
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette);
    }
    requestRepaint();
}

void TerminalView::updateMetrics()
{
    m_fonts[0] = m_font;
    m_fonts[1] = m_font;
    m_fonts[1].setBold(true);
    m_fonts[2] = m_font;
    m_fonts[2].setItalic(true);
    m_fonts[3] = m_fonts[1];
    m_fonts[3].setItalic(true);

    const QFontMetricsF metrics(m_font);
    m_cellWidth = qMax<qreal>(1.0, metrics.horizontalAdvance(QLatin1Char('M')));
    m_cellHeight = qMax<qreal>(1.0, qCeil(metrics.height()));
    m_ascent = metrics.ascent();

    // Every style variant advances exactly one cell per ASCII glyph, so runs
    // of text can be drawn with one drawText() and still land on the grid.
    for (QFont &variant : m_fonts) {
        variant.setKerning(false);
        const qreal advance = QFontMetricsF(variant).horizontalAdvance(QLatin1Char('M'));
        variant.setLetterSpacing(QFont::AbsoluteSpacing, m_cellWidth - advance);
    }
    updateGridSize();
    requestRepaint();
}

void TerminalView::updateGridSize()
{
    const int columns = qMax(2, int((width() - 2 * m_padding) / m_cellWidth));
    const int rows = qMax(1, int((height() - 2 * m_padding) / m_cellHeight));
    if (width() <= 0 || height() <= 0)
        return;
    if (columns != m_columns || rows != m_rows) {
        m_columns = columns;
        m_rows = rows;
        ghostty_terminal_resize(m_terminal, uint16_t(columns), uint16_t(rows), uint32_t(qRound(m_cellWidth)),
                                uint32_t(qRound(m_cellHeight)));
        if (m_pty)
            m_pty->resize(uint16_t(columns), uint16_t(rows), uint32_t(qRound(columns * m_cellWidth)),
                          uint32_t(qRound(rows * m_cellHeight)));
        Q_EMIT gridSizeChanged();
        // Deferred to the next frame: the panel narrows the terminal when
        // the scrollbar appears, and updating it from inside that geometry
        // change would re-enter the scrollbar's own `visible` binding.
        m_scrollStateDirty = true;
        requestRepaint();
    }
    if (m_wantStart && !m_pty)
        launchShell();
}

// --- process -------------------------------------------------------------------

bool TerminalView::isRunning() const
{
    return m_pty && m_pty->isRunning();
}

void TerminalView::start()
{
    if (isRunning())
        return;
    m_wantStart = true;
    if (m_columns > 0 && m_rows > 0)
        launchShell();
}

void TerminalView::restart()
{
    delete m_pty;
    m_pty = nullptr;
    ghostty_terminal_reset(m_terminal);
    applyColors();
    Q_EMIT runningChanged();
    start();
}

void TerminalView::launchShell()
{
    if (m_pty)
        return;
    m_pty = new TerminalPty(this);
    connect(m_pty, &TerminalPty::dataReceived, this, &TerminalView::feed);
    connect(m_pty, &TerminalPty::finished, this, [this](int exitCode, bool) {
        m_wantStart = false;
        Q_EMIT runningChanged();
        Q_EMIT finished(exitCode);
    });

    QString directory = m_initialDirectory;
    if (directory.startsWith(QLatin1String("file:")))
        directory = QUrl(directory).toLocalFile();
    if (directory.isEmpty() || !QFileInfo(directory).isDir())
        directory = QDir::homePath();

    QString shell = m_shellProgram.isEmpty() ? userShell() : m_shellProgram;
    if (!QFileInfo(shell).isExecutable())
        shell = userShell();
    if (!m_pty->start(shell, {}, directory, shellEnvironment(), uint16_t(m_columns), uint16_t(m_rows))) {
        const QByteArray message = "\x1b[31mLurviko: the shell could not be started.\x1b[0m\r\n";
        ghostty_terminal_vt_write(m_terminal, reinterpret_cast<const uint8_t *>(message.constData()),
                                  size_t(message.size()));
        delete m_pty;
        m_pty = nullptr;
        m_wantStart = false;
        requestRepaint();
        return;
    }
    m_currentDirectory = directory;
    Q_EMIT currentDirectoryChanged();
    Q_EMIT runningChanged();
}

void TerminalView::feed(const QByteArray &data)
{
    ghostty_terminal_vt_write(m_terminal, reinterpret_cast<const uint8_t *>(data.constData()), size_t(data.size()));
    // The scrollbar follows with the next frame, not with every chunk: with
    // a full scrollback its size changes as pages are pruned, and each
    // change would cost the window a frame of its own.
    m_scrollStateDirty = true;
    // Not restarted by every chunk: under continuous output the folder and
    // the shell's idle state are still checked every 200 ms.
    if (!m_directoryTimer->isActive())
        m_directoryTimer->start();
    if (m_search) {
        ghostty_search_feed(m_search);
        refreshSearch();
    }
    scheduleOutputRepaint();
}

// --- repaint scheduling ---------------------------------------------------------
//
// Repaints go through updatePolish(), which runs on the GUI thread right
// before the scene graph syncs: the render state is refreshed once per frame
// there, and only the rows libghostty reports as changed are handed to
// QQuickPaintedItem::update(QRect), so paint() redraws and uploads just that
// band. Terminals that are not visible (hidden panel, background tab, the
// parking pool) are not drawn at all until they are shown again.

namespace {
constexpr qint64 FrameIntervalMs = 33;
constexpr qint64 StreamingGapMs = 50;
}

void TerminalView::requestRepaint()
{
    m_fullRepaint = true;
    schedulePolish();
}

void TerminalView::scheduleOutputRepaint()
{
    const qint64 now = m_clock.elapsed();
    const bool streaming = now - m_lastFeedMs < StreamingGapMs;
    m_lastFeedMs = now;
    // A frame is already on its way and will include this chunk. Deciding
    // again before it ran would measure from the frame before it and start
    // a second, too early timer.
    if (m_polishPending)
        return;
    const qint64 sinceFrame = now - m_lastFrameMs;
    if (!streaming || sinceFrame >= FrameIntervalMs) {
        m_frameTimer->stop();
        schedulePolish();
    } else if (!m_frameTimer->isActive()) {
        m_frameTimer->start(int(FrameIntervalMs - sinceFrame));
    }
}

void TerminalView::schedulePolish()
{
    if (!isVisible() || !window()) {
        m_repaintPending = true;
        return;
    }
    m_repaintPending = false;
    m_polishPending = true;
    polish();
}

void TerminalView::updatePolish()
{
    QQuickPaintedItem::updatePolish();
    m_polishPending = false;
    if (!m_terminal)
        return;
    m_lastFrameMs = m_clock.elapsed();
    if (m_scrollStateDirty) {
        m_scrollStateDirty = false;
        refreshScrollState();
    }
    ghostty_render_state_update(m_renderState, m_terminal);
    m_renderStateReady = true;

    GhosttyRenderStateDirty dirty = GHOSTTY_RENDER_STATE_DIRTY_FULL;
    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty);
    GhosttyRenderStateCursor cursor = GHOSTTY_INIT_SIZED(GhosttyRenderStateCursor);
    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor);
    const int cursorRow = cursor.viewport_has_value ? int(cursor.viewport_y) : -1;

    if (m_fullRepaint || dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL) {
        update();
    } else {
        int first = INT_MAX;
        int last = -1;
        const auto mark = [&](int row) {
            if (row < 0 || row >= m_rows)
                return;
            first = qMin(first, row);
            last = qMax(last, row);
        };
        if (dirty == GHOSTTY_RENDER_STATE_DIRTY_PARTIAL) {
            ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &m_rowIterator);
            uint16_t y = 0;
            while (ghostty_render_state_row_iterator_next_dirty(m_rowIterator, &y))
                mark(int(y));
        }
        // The cursor is drawn here, not by libghostty: repaint the row it
        // left and the row it is on whenever anything changed.
        if (last >= 0 || cursorRow != m_lastCursorRow || m_cursorDirty) {
            mark(m_lastCursorRow);
            mark(cursorRow);
        }
        if (last >= 0) {
            const int top = qMax(0, qFloor(m_padding + first * m_cellHeight) - 1);
            const int bottom = qMin(qCeil(height()), qCeil(m_padding + (last + 1) * m_cellHeight) + 1);
            update(QRect(0, top, qCeil(width()), bottom - top));
        }
    }
    m_lastCursorRow = cursorRow;
    m_fullRepaint = false;
    m_cursorDirty = false;
    ghostty_render_state_clean(m_renderState);
}

void TerminalView::itemChange(ItemChange change, const ItemChangeData &value)
{
    QQuickPaintedItem::itemChange(change, value);
    const bool shown = (change == ItemVisibleHasChanged && value.boolValue) || (change == ItemSceneChange && value.window);
    const bool hidden = (change == ItemVisibleHasChanged && !value.boolValue) || (change == ItemSceneChange && !value.window);
    if (hidden) {
        // Qt may drop a polish request of an item that left the scene; do
        // not wait for it, and redraw everything once shown again.
        m_polishPending = false;
        m_repaintPending = true;
    } else if (shown) {
        refreshScrollState();
        requestRepaint();
    }
}

void TerminalView::writeToPty(const QByteArray &data)
{
    if (m_pty)
        m_pty->write(data);
}

void TerminalView::refreshWorkingDirectory()
{
    if (!m_pty || m_pty->pid() <= 0)
        return;
    const QString directory = QFileInfo(QStringLiteral("/proc/%1/cwd").arg(m_pty->pid())).symLinkTarget();
    if (!directory.isEmpty() && directory != m_currentDirectory) {
        m_currentDirectory = directory;
        Q_EMIT currentDirectoryChanged();
    }
}

void TerminalView::refreshShellIdle()
{
    const bool idle = m_pty && m_pty->shellIsForeground();
    if (idle != m_shellIdle) {
        m_shellIdle = idle;
        Q_EMIT shellIdleChanged();
    }
    if (idle && !m_pendingDirectory.isEmpty()) {
        const QString directory = m_pendingDirectory;
        changeDirectory(directory);
    }
}

bool TerminalView::changeDirectory(const QString &path)
{
    // A newer request always replaces one still waiting for the shell.
    m_pendingDirectory.clear();
    QString directory = path.startsWith(QLatin1String("file:")) ? QUrl(path).toLocalFile() : path;
    if (!m_pty || directory.isEmpty() || !QFileInfo(directory).isDir())
        return false;
    refreshWorkingDirectory();
    if (QFileInfo(directory).canonicalFilePath() == QFileInfo(m_currentDirectory).canonicalFilePath())
        return true;
    if (!m_pty->shellIsForeground()) {
        m_pendingDirectory = directory; // applied by refreshShellIdle()
        return false;
    }
    // Ctrl+E Ctrl+U clears whatever is typed at the prompt; the leading
    // space keeps the command out of bash/zsh history (ignorespace).
    QString quoted = directory;
    quoted.replace(QLatin1Char('\''), QLatin1String("'\\''"));
    writeToPty(QByteArray("\x05\x15") + " cd -- '" + quoted.toUtf8() + "'\r");
    scrollToBottom();
    return true;
}

// --- properties ------------------------------------------------------------------

void TerminalView::setInitialDirectory(const QString &directory)
{
    if (directory == m_initialDirectory)
        return;
    m_initialDirectory = directory;
    Q_EMIT initialDirectoryChanged();
}

void TerminalView::setAutoStart(bool autoStart)
{
    if (autoStart == m_autoStart)
        return;
    m_autoStart = autoStart;
    Q_EMIT autoStartChanged();
}

void TerminalView::setFont(const QFont &font)
{
    if (font == m_font)
        return;
    m_font = font;
    m_font.setStyleHint(QFont::Monospace, QFont::StyleStrategy(QFont::PreferAntialias));
    m_font.setFixedPitch(true);
    updateMetrics();
    Q_EMIT fontChanged();
}

void TerminalView::setBackgroundColor(const QColor &color)
{
    if (color == m_background || !color.isValid())
        return;
    m_background = color;
    m_background.setAlpha(255);
    applyColors();
    Q_EMIT colorsChanged();
}

void TerminalView::setForegroundColor(const QColor &color)
{
    if (color == m_foreground || !color.isValid())
        return;
    m_foreground = color;
    applyColors();
    Q_EMIT colorsChanged();
}

void TerminalView::setCursorColor(const QColor &color)
{
    if (color == m_cursor)
        return;
    m_cursor = color;
    applyColors();
    Q_EMIT colorsChanged();
}

void TerminalView::setSelectionColor(const QColor &color)
{
    if (color == m_selection || !color.isValid())
        return;
    m_selection = color;
    requestRepaint();
    Q_EMIT colorsChanged();
}

void TerminalView::setPadding(qreal padding)
{
    if (qFuzzyCompare(padding, m_padding))
        return;
    m_padding = qMax<qreal>(0, padding);
    updateGridSize();
    requestRepaint();
    Q_EMIT paddingChanged();
}

void TerminalView::setPassthroughShortcuts(const QStringList &shortcuts)
{
    if (shortcuts == m_passthroughShortcuts)
        return;
    m_passthroughShortcuts = shortcuts;
    Q_EMIT passthroughShortcutsChanged();
}

void TerminalView::setHasSelection(bool hasSelection)
{
    if (hasSelection == m_hasSelection)
        return;
    m_hasSelection = hasSelection;
    Q_EMIT selectionChanged();
}

// --- scrolling ---------------------------------------------------------------------

void TerminalView::refreshScrollState()
{
    GhosttyTerminalScrollbar bar{};
    if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar) != GHOSTTY_SUCCESS || bar.total == 0)
        return;
    const qreal size = qBound<qreal>(0.0, qreal(bar.len) / qreal(bar.total), 1.0);
    const qreal span = qreal(bar.total - qMin(bar.total, bar.len));
    const qreal position = span > 0 ? qreal(bar.offset) / span : 1.0;
    const bool scrolledBack = bar.offset + bar.len < bar.total;
    if (!qFuzzyCompare(size, m_scrollSize) || !qFuzzyCompare(position + 1, m_scrollPosition + 1)
        || scrolledBack != m_scrolledBack) {
        m_scrollSize = size;
        m_scrollPosition = position;
        m_scrolledBack = scrolledBack;
        Q_EMIT scrollChanged();
    }
}

void TerminalView::scrollToBottom()
{
    GhosttyTerminalScrollViewport scroll{};
    scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM;
    ghostty_terminal_scroll_viewport(m_terminal, scroll);
    refreshScrollState();
    requestRepaint();
}

void TerminalView::scrollTo(qreal position)
{
    GhosttyTerminalScrollbar bar{};
    if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar) != GHOSTTY_SUCCESS)
        return;
    const quint64 span = bar.total - qMin(bar.total, bar.len);
    GhosttyTerminalScrollViewport scroll{};
    scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW;
    scroll.value.row = size_t(qRound64(qBound<qreal>(0, position, 1) * qreal(span)));
    ghostty_terminal_scroll_viewport(m_terminal, scroll);
    refreshScrollState();
    requestRepaint();
}

void TerminalView::clearScrollback()
{
    const QByteArray clear = "\x1b[3J";
    ghostty_terminal_vt_write(m_terminal, reinterpret_cast<const uint8_t *>(clear.constData()), size_t(clear.size()));
    refreshScrollState();
    requestRepaint();
}

// --- painting ------------------------------------------------------------------------

void TerminalView::paint(QPainter *painter)
{
    // The GUI thread is blocked while the scene graph syncs, so reading the
    // engine here does not race with vt_write().
    // Source mode writes the translucent background as-is instead of
    // blending it over the previous frame.
    painter->setCompositionMode(QPainter::CompositionMode_Source);
    QColor base = m_background;
    base.setAlphaF(float(m_backgroundOpacity));
    painter->fillRect(QRectF(0, 0, width(), height()), base);
    painter->setCompositionMode(QPainter::CompositionMode_SourceOver);
    if (!m_terminal)
        return;

    // The render state is refreshed in updatePolish(); paint() only reads it.
    if (!m_renderStateReady) {
        ghostty_render_state_update(m_renderState, m_terminal);
        m_renderStateReady = true;
    }
    GhosttyRenderStateColors colors = GHOSTTY_INIT_SIZED(GhosttyRenderStateColors);
    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors);
    GhosttyRenderStateCursor cursor = GHOSTTY_INIT_SIZED(GhosttyRenderStateCursor);
    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor);

    QColor defaultFg = toColor(colors.foreground);
    QColor defaultBg = toColor(colors.background);
    if (modeEnabled(GHOSTTY_MODE_REVERSE_COLORS))
        std::swap(defaultFg, defaultBg);
    if (defaultBg != m_background) {
        QColor reverse = defaultBg;
        reverse.setAlphaF(float(m_backgroundOpacity));
        painter->setCompositionMode(QPainter::CompositionMode_Source);
        painter->fillRect(QRectF(0, 0, width(), height()), reverse);
        painter->setCompositionMode(QPainter::CompositionMode_SourceOver);
    }

    // Search matches visible in the viewport, row by row.
    struct Hit {
        int row, first, last;
        bool selected;
    };
    std::vector<Hit> hits;
    if (m_search && m_searchTotal > 0) {
        GhosttySelection storage[256];
        GhosttySelectionBuffer visible{storage, 256, 0};
        GhosttySelection current{};
        const bool hasCurrent = ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &current) == GHOSTTY_SUCCESS;
        GhosttyPointCoordinate currentStart{}, currentEnd{};
        const bool currentMapped = hasCurrent
            && ghostty_terminal_point_from_grid_ref(m_terminal, &current.start, GHOSTTY_POINT_TAG_VIEWPORT, &currentStart) == GHOSTTY_SUCCESS
            && ghostty_terminal_point_from_grid_ref(m_terminal, &current.end, GHOSTTY_POINT_TAG_VIEWPORT, &currentEnd) == GHOSTTY_SUCCESS;
        if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &visible) == GHOSTTY_SUCCESS) {
            for (size_t i = 0; i < qMin(visible.len, visible.cap); ++i) {
                GhosttyPointCoordinate start{}, end{};
                if (ghostty_terminal_point_from_grid_ref(m_terminal, &storage[i].start, GHOSTTY_POINT_TAG_VIEWPORT, &start) != GHOSTTY_SUCCESS
                    || ghostty_terminal_point_from_grid_ref(m_terminal, &storage[i].end, GHOSTTY_POINT_TAG_VIEWPORT, &end) != GHOSTTY_SUCCESS)
                    continue;
                const bool selected = currentMapped && start.x == currentStart.x && start.y == currentStart.y
                                      && end.x == currentEnd.x && end.y == currentEnd.y;
                for (uint32_t y = start.y; y <= end.y && int(y) < m_rows; ++y)
                    hits.push_back({int(y), y == start.y ? int(start.x) : 0, y == end.y ? int(end.x) : m_columns - 1, selected});
            }
        }
    }
    const QColor matchColor(0xF2, 0xBD, 0x66);

    const QColor cursorColor = colors.cursor_has_value ? toColor(colors.cursor) : defaultFg;
    const bool focused = hasActiveFocus();
    const bool cursorShown = cursor.visible && cursor.viewport_has_value
                             && (!focused || !cursor.blinking || m_cursorBlinkOn);

    const auto cellX = [this](int column) { return qRound(m_padding + column * m_cellWidth); };
    const auto cellY = [this](int row) { return qRound(m_padding + row * m_cellHeight); };

    painter->setRenderHint(QPainter::TextAntialiasing, true);

    // update(QRect) clips the painter to the changed rows; rows outside the
    // clip keep their pixels from the previous frame and are skipped.
    int firstRow = 0;
    int lastRow = m_rows - 1;
    if (painter->hasClipping()) {
        const QRectF clip = painter->clipBoundingRect();
        firstRow = qMax(0, int(qFloor((clip.top() - m_padding) / m_cellHeight)));
        lastRow = qMin(m_rows - 1, int(qCeil((clip.bottom() - m_padding) / m_cellHeight)));
    }

    // Reused between rows and frames: no allocation per cell. paint() only
    // runs on the render thread, one item at a time.
    static thread_local std::vector<DrawCell> cellBuffer;
    static thread_local QString run;
    if (cellBuffer.size() < size_t(m_columns))
        cellBuffer.resize(size_t(m_columns));
    std::vector<DrawCell> &cells = cellBuffer;
    int cellCount = 0;

    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &m_rowIterator);
    int row = 0;
    while (ghostty_render_state_row_iterator_next(m_rowIterator)) {
        if (row > lastRow)
            break;
        if (row < firstRow) {
            ++row;
            continue;
        }
        ghostty_render_state_row_get(m_rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &m_rowCells);
        cellCount = 0;
        while (ghostty_render_state_row_cells_next(m_rowCells)) {
            if (size_t(cellCount) >= cells.size())
                cells.resize(cells.size() + 16);
            DrawCell &cell = cells[size_t(cellCount)];
            cell.text.resize(0); // keeps the buffer
            cell.ascii = true;
            cell.underlineColor = QColor();
            uint32_t codepoints[16];
            GhosttyCodepointBuffer graphemes{codepoints, 16, 0};
            ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
                                               &graphemes);
            const size_t count = qMin(graphemes.len, graphemes.cap);
            for (size_t i = 0; i < count; ++i) {
                const char32_t cp = char32_t(codepoints[i]);
                if (QChar::requiresSurrogates(cp)) {
                    cell.text.append(QChar(QChar::highSurrogate(cp)));
                    cell.text.append(QChar(QChar::lowSurrogate(cp)));
                } else {
                    cell.text.append(QChar(char16_t(cp)));
                }
                if (cp >= 0x7f)
                    cell.ascii = false;
            }

            cell.wide = GHOSTTY_CELL_WIDE_NARROW;
            GhosttyCell raw = 0;
            if (ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
                == GHOSTTY_SUCCESS)
                ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &cell.wide);

            GhosttyStyle style{};
            ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style);
            GhosttyColorRgb rgb{};
            cell.fg = ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &rgb)
                              == GHOSTTY_SUCCESS
                          ? toColor(rgb)
                          : defaultFg;
            cell.hasBg = ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                                                            &rgb)
                         == GHOSTTY_SUCCESS;
            cell.bg = cell.hasBg ? toColor(rgb) : defaultBg;
            cell.bold = style.flags & GHOSTTY_STYLE_FLAG_BOLD;
            cell.italic = style.flags & GHOSTTY_STYLE_FLAG_ITALIC;
            cell.faint = style.flags & GHOSTTY_STYLE_FLAG_FAINT;
            cell.invisible = style.flags & GHOSTTY_STYLE_FLAG_INVISIBLE;
            cell.strike = style.flags & GHOSTTY_STYLE_FLAG_STRIKETHROUGH;
            cell.overline = style.flags & GHOSTTY_STYLE_FLAG_OVERLINE;
            cell.underline = GHOSTTY_STYLE_UNDERLINE(style);
            if (cell.underline != GHOSTTY_SGR_UNDERLINE_NONE) {
                switch (style.underline_color.tag) {
                case GHOSTTY_STYLE_COLOR_RGB: cell.underlineColor = toColor(style.underline_color.value.rgb); break;
                case GHOSTTY_STYLE_COLOR_PALETTE:
                    cell.underlineColor = toColor(colors.palette[style.underline_color.value.palette]);
                    break;
                default: break;
                }
            }
            if (style.flags & GHOSTTY_STYLE_FLAG_INVERSE) {
                const QColor fg = cell.fg;
                cell.fg = cell.hasBg ? cell.bg : defaultBg;
                cell.bg = fg;
                cell.hasBg = true;
            }
            bool selected = false;
            ghostty_render_state_row_cells_get(m_rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected);
            if (selected) {
                cell.bg = cell.hasBg ? cell.bg : defaultBg;
                const qreal a = m_selection.alphaF();
                cell.bg = QColor::fromRgbF(cell.bg.redF() * (1 - a) + m_selection.redF() * a,
                                           cell.bg.greenF() * (1 - a) + m_selection.greenF() * a,
                                           cell.bg.blueF() * (1 - a) + m_selection.blueF() * a);
                cell.hasBg = true;
            }
            const int column = cellCount;
            for (const Hit &hit : hits) {
                if (hit.row != row || column < hit.first || column > hit.last)
                    continue;
                if (hit.selected) {
                    cell.bg = matchColor;
                    cell.fg = QColor(0x1A, 0x20, 0x30);
                } else {
                    const QColor under = cell.hasBg ? cell.bg : defaultBg;
                    cell.bg = QColor::fromRgbF(under.redF() * 0.6f + matchColor.redF() * 0.4f,
                                               under.greenF() * 0.6f + matchColor.greenF() * 0.4f,
                                               under.blueF() * 0.6f + matchColor.blueF() * 0.4f);
                }
                cell.hasBg = true;
            }
            if (cell.faint)
                cell.fg.setAlphaF(0.55f);
            ++cellCount;
        }

        const int y0 = cellY(row);
        const int y1 = cellY(row + 1);

        // Backgrounds: merge equal neighbours into one rectangle.
        for (int x = 0; x < cellCount;) {
            if (!cells[size_t(x)].hasBg) {
                ++x;
                continue;
            }
            int end = x + 1;
            while (end < cellCount && cells[size_t(end)].hasBg && cells[size_t(end)].bg == cells[size_t(x)].bg)
                ++end;
            painter->fillRect(QRect(cellX(x), y0, cellX(end) - cellX(x), y1 - y0), cells[size_t(x)].bg);
            x = end;
        }

        // Text: runs of ASCII cells sharing a style become one drawText();
        // everything else is drawn cell by cell at its exact grid position.
        const qreal baseline = y0 + m_ascent;
        for (int x = 0; x < cellCount;) {
            const DrawCell &first = cells[size_t(x)];
            if (first.text.isEmpty() || first.invisible || first.text == QLatin1String(" ")) {
                ++x;
                continue;
            }
            int end = x + 1;
            run.resize(0);
            run += first.text;
            if (first.ascii) {
                while (end < cellCount) {
                    const DrawCell &next = cells[size_t(end)];
                    if (!next.ascii || next.invisible || next.fg != first.fg || next.bold != first.bold
                        || next.italic != first.italic)
                        break;
                    if (next.text.isEmpty())
                        run += QLatin1Char(' ');
                    else
                        run += next.text;
                    ++end;
                }
                // Trailing blanks of a run draw nothing.
                int trimmed = int(run.size());
                while (trimmed > 0 && run.at(trimmed - 1) == QLatin1Char(' '))
                    --trimmed;
                run.truncate(trimmed);
            }
            if (!first.ascii && first.text.size() <= 2) {
                const char32_t cp = first.text.toUcs4().value(0);
                if (drawBoxCharacter(painter, QRect(cellX(x), y0, cellX(x + 1) - cellX(x), y1 - y0), cp, first.fg)) {
                    x = end;
                    continue;
                }
            }
            painter->setFont(m_fonts[(first.bold ? 1 : 0) + (first.italic ? 2 : 0)]);
            painter->setPen(first.fg);
            painter->drawText(QPointF(cellX(x), baseline), run);
            x = end;
        }

        // Decorations
        for (int x = 0; x < cellCount; ++x) {
            const DrawCell &cell = cells[size_t(x)];
            const int left = cellX(x);
            const int right = cellX(x + 1);
            const QColor lineColor = cell.underlineColor.isValid() ? cell.underlineColor : cell.fg;
            if (cell.underline != GHOSTTY_SGR_UNDERLINE_NONE) {
                const int uy = qMin(y1 - 1, int(baseline + 2));
                painter->fillRect(QRect(left, uy, right - left, 1), lineColor);
                if (cell.underline == GHOSTTY_SGR_UNDERLINE_DOUBLE)
                    painter->fillRect(QRect(left, qMin(y1 - 1, uy + 2), right - left, 1), lineColor);
            }
            if (cell.strike)
                painter->fillRect(QRect(left, int(y0 + m_cellHeight / 2), right - left, 1), cell.fg);
            if (m_link.row == row && x >= m_link.startColumn && x <= m_link.endColumn)
                painter->fillRect(QRect(left, qMin(y1 - 1, int(baseline + 2)), right - left, 1), cell.fg);
            if (cell.overline)
                painter->fillRect(QRect(left, y0, right - left, 1), cell.fg);
        }

        // Cursor
        if (cursorShown && cursor.viewport_y == row) {
            const int column = cursor.viewport_x;
            const bool wide = column < cellCount && cells[size_t(column)].wide == GHOSTTY_CELL_WIDE_WIDE;
            const QRect box(cellX(column), y0, cellX(column + (wide ? 2 : 1)) - cellX(column), y1 - y0);
            const GhosttyCursorStyle shape = focused ? cursor.visual_style : GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW;
            switch (shape) {
            case GHOSTTY_CURSOR_STYLE_BAR:
                painter->fillRect(QRect(box.left(), box.top(), 2, box.height()), cursorColor);
                break;
            case GHOSTTY_CURSOR_STYLE_UNDERLINE:
                painter->fillRect(QRect(box.left(), box.bottom() - 1, box.width(), 2), cursorColor);
                break;
            case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW:
                painter->setPen(cursorColor);
                painter->setBrush(Qt::NoBrush);
                painter->drawRect(box.adjusted(0, 0, -1, -1));
                break;
            default:
                painter->fillRect(box, cursorColor);
                if (column < cellCount && !cells[size_t(column)].text.isEmpty()) {
                    const DrawCell &under = cells[size_t(column)];
                    painter->setFont(m_fonts[(under.bold ? 1 : 0) + (under.italic ? 2 : 0)]);
                    painter->setPen(under.hasBg ? under.bg : defaultBg);
                    painter->drawText(QPointF(box.left(), baseline), under.text);
                }
                break;
            }
        }

        // Input method pre-edit text, drawn over the cursor position.
        if (!m_preedit.isEmpty() && cursor.viewport_has_value && cursor.viewport_y == row) {
            const QFontMetricsF metrics(m_fonts[0]);
            const QRectF box(cellX(cursor.viewport_x), y0, metrics.horizontalAdvance(m_preedit), y1 - y0);
            painter->fillRect(box, defaultBg);
            painter->setFont(m_fonts[0]);
            painter->setPen(defaultFg);
            painter->drawText(QPointF(box.left(), baseline), m_preedit);
            painter->fillRect(QRectF(box.left(), y1 - 2, box.width(), 1), defaultFg);
        }
        ++row;
    }
}

// --- geometry & lifecycle --------------------------------------------------------------

void TerminalView::componentComplete()
{
    QQuickPaintedItem::componentComplete();
    if (m_autoStart)
        start();
}

void TerminalView::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickPaintedItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size())
        updateGridSize();
}

// --- keyboard ----------------------------------------------------------------------------

bool TerminalView::isPassthrough(const QKeyEvent *event) const
{
    if (m_passthroughShortcuts.isEmpty())
        return false;
    const QKeySequence pressed(event->keyCombination());
    for (const QString &shortcut : m_passthroughShortcuts) {
        const QKeySequence sequence(shortcut, QKeySequence::PortableText);
        if (!sequence.isEmpty() && sequence.matches(pressed) == QKeySequence::ExactMatch)
            return true;
    }
    return false;
}

bool TerminalView::event(QEvent *event)
{
    // A focused terminal owns the keyboard: application shortcuts such as
    // Ctrl+C, Delete or F2 must reach the shell, except the ones the panel
    // asked to keep (e.g. the toggle shortcut).
    if (event->type() == QEvent::ShortcutOverride) {
        auto *keyEvent = static_cast<QKeyEvent *>(event);
        if (!isPassthrough(keyEvent)) {
            event->accept();
            return true;
        }
    }
    return QQuickPaintedItem::event(event);
}

bool TerminalView::handleLocalShortcut(QKeyEvent *event)
{
    const Qt::KeyboardModifiers mods = event->modifiers() & ~Qt::KeypadModifier;
    const int key = event->key();
    // Configurable terminal shortcuts (Keyboard Shortcuts > Terminal).
    if (const QString action = actionFor(event); !action.isEmpty()) {
        if (action == QLatin1String("terminal_copy"))
            copy();
        else if (action == QLatin1String("terminal_paste"))
            paste();
        else if (action == QLatin1String("terminal_select_all"))
            selectAll();
        else
            Q_EMIT actionTriggered(action);
        return true;
    }
    if (mods == Qt::ShiftModifier) {
        GhosttyTerminalScreen screen{};
        ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
        const bool primary = screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY;
        GhosttyTerminalScrollViewport scroll{};
        switch (key) {
        case Qt::Key_Insert:
            if (QGuiApplication::clipboard()->supportsSelection()) {
                pasteText(QGuiApplication::clipboard()->text(QClipboard::Selection));
                return true;
            }
            paste();
            return true;
        case Qt::Key_PageUp:
        case Qt::Key_PageDown:
            if (!primary)
                return false;
            scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA;
            scroll.value.delta = intptr_t(key == Qt::Key_PageUp ? -1 : 1) * intptr_t(qMax(1, m_rows - 1));
            break;
        case Qt::Key_Home:
        case Qt::Key_End:
            if (!primary)
                return false;
            scroll.tag = key == Qt::Key_Home ? GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP : GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM;
            break;
        default:
            return false;
        }
        ghostty_terminal_scroll_viewport(m_terminal, scroll);
        refreshScrollState();
        requestRepaint();
        return true;
    }
    return false;
}

void TerminalView::sendKey(QKeyEvent *event, GhosttyKeyAction action)
{
    const bool keypad = event->modifiers() & Qt::KeypadModifier;
    const GhosttyKey key = mapKey(event->key(), keypad);
    const QString text = event->text();
    const bool printable = isPrintable(text);
    if (key == GHOSTTY_KEY_UNIDENTIFIED && !printable)
        return;

    GhosttyMods mods = toMods(event->modifiers());
    ghostty_key_encoder_set_from_terminal(m_keyEncoder, m_terminal);
    ghostty_key_event_set_action(m_keyEvent, action);
    ghostty_key_event_set_key(m_keyEvent, key);
    ghostty_key_event_set_mods(m_keyEvent, mods);
    // Shift produced the text (e.g. "A" or "!"), so the encoder must not
    // report it as a modifier again.
    ghostty_key_event_set_consumed_mods(m_keyEvent, printable ? (mods & GHOSTTY_MODS_SHIFT) : GhosttyMods(0));
    ghostty_key_event_set_unshifted_codepoint(m_keyEvent, unshiftedCodepoint(event->key(), text));
    const QByteArray utf8 = printable ? text.toUtf8() : QByteArray();
    ghostty_key_event_set_utf8(m_keyEvent, GhosttyString{reinterpret_cast<const uint8_t *>(utf8.constData()),
                                                         size_t(utf8.size())});

    uint8_t buffer[128];
    size_t written = 0;
    if (ghostty_key_encoder_encode(m_keyEncoder, m_keyEvent, buffer, sizeof buffer, &written) == GHOSTTY_SUCCESS
        && written > 0) {
        writeToPty(QByteArray(reinterpret_cast<const char *>(buffer), qsizetype(written)));
        if (action != GHOSTTY_KEY_ACTION_RELEASE && m_scrolledBack)
            scrollToBottom();
    }
}

void TerminalView::keyPressEvent(QKeyEvent *event)
{
    if (event->key() == Qt::Key_Control)
        updateHoveredLink(m_lastDragPosition, event->modifiers() | Qt::ControlModifier);
    if (handleLocalShortcut(event)) {
        event->accept();
        return;
    }
    resetCursorBlink();
    sendKey(event, event->isAutoRepeat() ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS);
    event->accept();
    m_directoryTimer->start();
}

void TerminalView::keyReleaseEvent(QKeyEvent *event)
{
    if (event->key() == Qt::Key_Control)
        updateHoveredLink(m_lastDragPosition, event->modifiers() & ~Qt::ControlModifier);
    // Only programs that enabled the Kitty protocol's release reports get
    // anything here; the encoder returns nothing otherwise.
    if (!event->isAutoRepeat())
        sendKey(event, GHOSTTY_KEY_ACTION_RELEASE);
    event->accept();
}

void TerminalView::inputMethodEvent(QInputMethodEvent *event)
{
    if (!event->commitString().isEmpty())
        sendText(event->commitString());
    m_preedit = event->preeditString();
    requestRepaint();
    event->accept();
}

QVariant TerminalView::inputMethodQuery(Qt::InputMethodQuery query) const
{
    switch (query) {
    case Qt::ImEnabled:
        return true;
    case Qt::ImCursorRectangle: {
        uint16_t x = 0;
        uint16_t y = 0;
        ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x);
        ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y);
        return QRectF(m_padding + x * m_cellWidth, m_padding + y * m_cellHeight, m_cellWidth, m_cellHeight);
    }
    case Qt::ImFont:
        return m_font;
    case Qt::ImHints:
        return int(Qt::ImhNoPredictiveText | Qt::ImhNoAutoUppercase | Qt::ImhPreferLatin);
    default:
        return QQuickPaintedItem::inputMethodQuery(query);
    }
}

void TerminalView::resetCursorBlink()
{
    m_cursorBlinkOn = true;
    if (hasActiveFocus())
        m_blinkTimer->start();
    m_cursorDirty = true;
    schedulePolish();
}

void TerminalView::focusInEvent(QFocusEvent *event)
{
    QQuickPaintedItem::focusInEvent(event);
    if (modeEnabled(GHOSTTY_MODE_FOCUS_EVENT)) {
        uint8_t buffer[8];
        size_t written = 0;
        if (ghostty_focus_encode(GHOSTTY_FOCUS_GAINED, buffer, sizeof buffer, &written) == GHOSTTY_SUCCESS)
            writeToPty(QByteArray(reinterpret_cast<const char *>(buffer), qsizetype(written)));
    }
    resetCursorBlink();
}

void TerminalView::focusOutEvent(QFocusEvent *event)
{
    QQuickPaintedItem::focusOutEvent(event);
    if (modeEnabled(GHOSTTY_MODE_FOCUS_EVENT)) {
        uint8_t buffer[8];
        size_t written = 0;
        if (ghostty_focus_encode(GHOSTTY_FOCUS_LOST, buffer, sizeof buffer, &written) == GHOSTTY_SUCCESS)
            writeToPty(QByteArray(reinterpret_cast<const char *>(buffer), qsizetype(written)));
    }
    m_blinkTimer->stop();
    m_cursorBlinkOn = true;
    requestRepaint();
}

// --- mouse --------------------------------------------------------------------------------

bool TerminalView::mouseTrackingActive(Qt::KeyboardModifiers modifiers) const
{
    // Shift always selects text, even inside mouse-aware programs.
    if (modifiers & Qt::ShiftModifier)
        return false;
    bool tracking = false;
    ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
    return tracking;
}

bool TerminalView::sendMouse(GhosttyMouseAction action, Qt::MouseButton button, const QPointF &position,
                             Qt::KeyboardModifiers modifiers)
{
    ghostty_mouse_encoder_set_from_terminal(m_mouseEncoder, m_terminal);
    GhosttyMouseEncoderSize size = GHOSTTY_INIT_SIZED(GhosttyMouseEncoderSize);
    size.screen_width = uint32_t(qMax<qreal>(0, width()));
    size.screen_height = uint32_t(qMax<qreal>(0, height()));
    size.cell_width = uint32_t(qMax(1, qRound(m_cellWidth)));
    size.cell_height = uint32_t(qMax(1, qRound(m_cellHeight)));
    size.padding_left = size.padding_right = size.padding_top = size.padding_bottom = uint32_t(qRound(m_padding));
    ghostty_mouse_encoder_set(m_mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size);
    const bool anyPressed = m_trackedButtons != Qt::NoButton;
    ghostty_mouse_encoder_set(m_mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &anyPressed);

    ghostty_mouse_event_set_action(m_mouseEvent, action);
    const GhosttyMouseButton mapped = toMouseButton(button);
    if (mapped == GHOSTTY_MOUSE_BUTTON_UNKNOWN)
        ghostty_mouse_event_clear_button(m_mouseEvent);
    else
        ghostty_mouse_event_set_button(m_mouseEvent, mapped);
    ghostty_mouse_event_set_mods(m_mouseEvent, toMods(modifiers));
    ghostty_mouse_event_set_position(m_mouseEvent, GhosttyMousePosition{float(position.x()), float(position.y())});

    uint8_t buffer[64];
    size_t written = 0;
    if (ghostty_mouse_encoder_encode(m_mouseEncoder, m_mouseEvent, buffer, sizeof buffer, &written) != GHOSTTY_SUCCESS)
        return false;
    if (written > 0)
        writeToPty(QByteArray(reinterpret_cast<const char *>(buffer), qsizetype(written)));
    return true;
}

bool TerminalView::gridRefAt(const QPointF &position, GhosttyGridRef *ref) const
{
    if (m_columns <= 0 || m_rows <= 0)
        return false;
    GhosttyPoint point{};
    point.tag = GHOSTTY_POINT_TAG_VIEWPORT;
    point.value.coordinate.x = uint16_t(qBound(0, int((position.x() - m_padding) / m_cellWidth), m_columns - 1));
    point.value.coordinate.y = uint32_t(qBound(0, int((position.y() - m_padding) / m_cellHeight), m_rows - 1));
    *ref = GhosttyGridRef{};
    return ghostty_terminal_grid_ref(m_terminal, point, ref) == GHOSTTY_SUCCESS;
}

void TerminalView::selectionGesture(GhosttySelectionGestureEventType type, const QPointF &position)
{
    GhosttyGridRef ref{};
    if (!gridRefAt(position, &ref))
        return;
    GhosttySelectionGestureEvent event = nullptr;
    if (ghostty_selection_gesture_event_new(nullptr, &event, type) != GHOSTTY_SUCCESS)
        return;
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref);
    if (type != GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE) {
        const GhosttySurfacePosition surface{position.x(), position.y()};
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &surface);
    }
    if (type == GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS) {
        const uint64_t now = uint64_t(m_clock.nsecsElapsed());
        const uint64_t interval = RepeatClickIntervalNs;
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, &now);
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, &interval);
    }
    if (type == GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG) {
        GhosttySelectionGestureGeometry geometry{};
        geometry.columns = uint32_t(m_columns);
        geometry.cell_width = uint32_t(qMax(1, qRound(m_cellWidth)));
        geometry.padding_left = uint32_t(qRound(m_padding));
        geometry.screen_height = uint32_t(qMax<qreal>(0, height()));
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry);
    }

    GhosttySelection selection{};
    const GhosttyResult result = ghostty_selection_gesture_event(m_gesture, m_terminal, event, &selection);
    ghostty_selection_gesture_event_free(event);

    if (result == GHOSTTY_SUCCESS) {
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
        setHasSelection(true);
    } else if (type == GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS) {
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nullptr);
        setHasSelection(false);
    }
    requestRepaint();
}

void TerminalView::mousePressEvent(QMouseEvent *event)
{
    forceActiveFocus(Qt::MouseFocusReason);
    const QPointF position = event->position();
    // Ctrl+click opens the link under the pointer.
    if (event->button() == Qt::LeftButton && (event->modifiers() & Qt::ControlModifier)) {
        updateHoveredLink(position, event->modifiers());
        if (!m_link.url.isEmpty()) {
            QDesktopServices::openUrl(QUrl(m_link.url));
            event->accept();
            return;
        }
    }
    if (mouseTrackingActive(event->modifiers())) {
        m_trackedButtons |= event->button();
        setAcceptHoverEvents(true);
        sendMouse(GHOSTTY_MOUSE_ACTION_PRESS, event->button(), position, event->modifiers());
        event->accept();
        return;
    }
    switch (event->button()) {
    case Qt::LeftButton:
        m_selecting = true;
        selectionGesture(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS, position);
        break;
    case Qt::MiddleButton:
        if (QGuiApplication::clipboard()->supportsSelection())
            pasteText(QGuiApplication::clipboard()->text(QClipboard::Selection));
        break;
    case Qt::RightButton:
        Q_EMIT contextMenuRequested(position.x(), position.y());
        break;
    default:
        break;
    }
    event->accept();
}

void TerminalView::mouseDoubleClickEvent(QMouseEvent *event)
{
    // The gesture counts repeated presses itself (word / line selection).
    mousePressEvent(event);
}

void TerminalView::mouseMoveEvent(QMouseEvent *event)
{
    if (m_trackedButtons != Qt::NoButton) {
        sendMouse(GHOSTTY_MOUSE_ACTION_MOTION, Qt::NoButton, event->position(), event->modifiers());
    } else if (m_selecting) {
        m_lastDragPosition = event->position();
        selectionGesture(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG, event->position());
        // Past the top or bottom edge the selection keeps scrolling.
        GhosttySelectionGestureAutoscroll direction = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE;
        ghostty_selection_gesture_get(m_gesture, m_terminal, GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL, &direction);
        if (direction != GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE) {
            if (!m_autoscrollTimer->isActive())
                m_autoscrollTimer->start();
        } else {
            m_autoscrollTimer->stop();
        }
    }
    event->accept();
}

void TerminalView::hoverMoveEvent(QHoverEvent *event)
{
    m_lastDragPosition = event->position();
    if (mouseTrackingActive(event->modifiers()))
        sendMouse(GHOSTTY_MOUSE_ACTION_MOTION, Qt::NoButton, event->position(), event->modifiers());
    updateHoveredLink(event->position(), event->modifiers());
}

void TerminalView::mouseReleaseEvent(QMouseEvent *event)
{
    if (m_trackedButtons & event->button()) {
        m_trackedButtons &= ~event->button();
        sendMouse(GHOSTTY_MOUSE_ACTION_RELEASE, event->button(), event->position(), event->modifiers());
    } else if (m_selecting && event->button() == Qt::LeftButton) {
        m_selecting = false;
        m_autoscrollTimer->stop();
        selectionGesture(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE, event->position());
        // X11/Wayland convention: selecting text fills the primary selection.
        if (m_hasSelection && QGuiApplication::clipboard()->supportsSelection()) {
            const QString text = selectedText();
            if (!text.isEmpty())
                QGuiApplication::clipboard()->setText(text, QClipboard::Selection);
        }
    }
    event->accept();
}

void TerminalView::wheelEvent(QWheelEvent *event)
{
    qreal rows = 0;
    if (!event->pixelDelta().isNull())
        rows = -qreal(event->pixelDelta().y()) / m_cellHeight;
    else
        rows = -qreal(event->angleDelta().y()) / 120.0 * 3.0;
    m_wheelRemainder += rows;
    const int steps = int(m_wheelRemainder);
    m_wheelRemainder -= steps;
    if (steps == 0) {
        event->accept();
        return;
    }

    if (mouseTrackingActive(event->modifiers())) {
        // Wheel "buttons" 4 (up) and 5 (down).
        for (int i = 0; i < qAbs(steps); ++i)
            sendMouse(GHOSTTY_MOUSE_ACTION_PRESS, steps < 0 ? WheelUp : WheelDown, event->position(),
                      event->modifiers());
        event->accept();
        return;
    }

    GhosttyTerminalScreen screen{};
    ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
    if (screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE) {
        // less, man, vim without mouse support: scroll with arrow keys.
        QKeyEvent arrow(QEvent::KeyPress, steps < 0 ? Qt::Key_Up : Qt::Key_Down, Qt::NoModifier);
        for (int i = 0; i < qAbs(steps); ++i)
            sendKey(&arrow, GHOSTTY_KEY_ACTION_PRESS);
        event->accept();
        return;
    }

    GhosttyTerminalScrollViewport scroll{};
    scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA;
    scroll.value.delta = steps;
    ghostty_terminal_scroll_viewport(m_terminal, scroll);
    refreshScrollState();
    requestRepaint();
    event->accept();
}

// --- clipboard ------------------------------------------------------------------------------

QString TerminalView::selectedText() const
{
    GhosttySelection selection{};
    if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) != GHOSTTY_SUCCESS)
        return QString();
    GhosttyFormatter formatter = nullptr;
    if (ghostty_formatter_terminal_new(nullptr, &formatter, m_terminal) != GHOSTTY_SUCCESS)
        return QString();
    const GhosttyFormatterFormat plain = GHOSTTY_FORMATTER_FORMAT_PLAIN;
    const bool yes = true;
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &plain);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &yes);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &yes);
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection);
    uint8_t *buffer = nullptr;
    size_t length = 0;
    QString text;
    if (ghostty_formatter_format_alloc(formatter, nullptr, &buffer, &length) == GHOSTTY_SUCCESS) {
        text = QString::fromUtf8(reinterpret_cast<const char *>(buffer), qsizetype(length));
        ghostty_free(nullptr, buffer, length);
    }
    ghostty_formatter_free(formatter);
    return text;
}

void TerminalView::copy()
{
    const QString text = selectedText();
    if (!text.isEmpty())
        QGuiApplication::clipboard()->setText(text);
}

void TerminalView::paste()
{
    pasteText(QGuiApplication::clipboard()->text());
}

void TerminalView::pasteText(const QString &text)
{
    if (text.isEmpty() || !m_pty)
        return;
    QByteArray data = text.toUtf8();
    const bool bracketed = modeEnabled(GHOSTTY_MODE_BRACKETED_PASTE);
    size_t needed = 0;
    ghostty_paste_encode(data.data(), size_t(data.size()), bracketed, nullptr, 0, &needed);
    QByteArray encoded(qsizetype(needed), Qt::Uninitialized);
    size_t written = 0;
    if (ghostty_paste_encode(data.data(), size_t(data.size()), bracketed, reinterpret_cast<uint8_t *>(encoded.data()),
                             size_t(encoded.size()), &written)
        == GHOSTTY_SUCCESS) {
        encoded.truncate(qsizetype(written));
        writeToPty(encoded);
    }
    scrollToBottom();
    forceActiveFocus(Qt::OtherFocusReason);
}

void TerminalView::sendText(const QString &text)
{
    if (text.isEmpty())
        return;
    writeToPty(text.toUtf8());
    if (m_scrolledBack)
        scrollToBottom();
}

void TerminalView::selectAll()
{
    GhosttySelection selection{};
    if (ghostty_terminal_select_all(m_terminal, &selection) == GHOSTTY_SUCCESS) {
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
        setHasSelection(true);
        requestRepaint();
    }
}

void TerminalView::clearSelection()
{
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nullptr);
    setHasSelection(false);
    requestRepaint();
}

bool TerminalView::modeEnabled(GhosttyMode mode) const
{
    GhosttyTerminalModeConfig config{};
    config.mode = mode;
    return ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS && config.value;
}

// --- settings ---------------------------------------------------------------------------------

void TerminalView::setBackgroundOpacity(qreal opacity)
{
    opacity = qBound<qreal>(0.2, opacity, 1.0);
    if (qFuzzyCompare(opacity, m_backgroundOpacity))
        return;
    m_backgroundOpacity = opacity;
    setOpaquePainting(opacity >= 1.0);
    requestRepaint();
    Q_EMIT colorsChanged();
}

void TerminalView::setAnsiPalette(const QVariantList &palette)
{
    if (palette == m_ansiPalette)
        return;
    m_ansiPalette = palette;
    applyColors();
    Q_EMIT colorsChanged();
}

void TerminalView::setScrollbackLines(int lines)
{
    lines = qBound(100, lines, 1'000'000);
    if (lines == m_scrollbackLines)
        return;
    m_scrollbackLines = lines;
    const size_t value = size_t(lines);
    const size_t unlimitedBytes = SIZE_MAX; // see createEngine()
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &unlimitedBytes);
    ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &value);
    refreshScrollState();
    Q_EMIT scrollbackLinesChanged();
}

void TerminalView::setShellProgram(const QString &program)
{
    if (program == m_shellProgram)
        return;
    m_shellProgram = program; // used by the next start()/restart()
    Q_EMIT shellProgramChanged();
}

void TerminalView::setActionShortcuts(const QVariantMap &shortcuts)
{
    if (shortcuts == m_actionShortcuts)
        return;
    m_actionShortcuts = shortcuts;
    Q_EMIT actionShortcutsChanged();
}

QString TerminalView::actionFor(const QKeyEvent *event) const
{
    if (m_actionShortcuts.isEmpty())
        return QString();
    const QKeySequence pressed(event->keyCombination());
    for (auto it = m_actionShortcuts.cbegin(); it != m_actionShortcuts.cend(); ++it) {
        for (const QString &text : it.value().toStringList()) {
            const QKeySequence sequence(text, QKeySequence::PortableText);
            if (!sequence.isEmpty() && sequence.matches(pressed) == QKeySequence::ExactMatch)
                return it.key();
        }
    }
    return QString();
}

QString TerminalView::foregroundProgram() const
{
    if (!m_pty || !m_pty->isRunning() || m_pty->shellIsForeground())
        return QString();
    const qint64 group = m_pty->foregroundProcessGroup();
    if (group <= 0)
        return QString();
    QFile comm(QStringLiteral("/proc/%1/comm").arg(group));
    if (!comm.open(QIODevice::ReadOnly))
        return QStringLiteral("?");
    return QString::fromLocal8Bit(comm.readAll()).trimmed();
}

// --- search -------------------------------------------------------------------------------------

void TerminalView::search(const QString &text)
{
    if (text.isEmpty()) {
        clearSearch();
        return;
    }
    if (!m_search && ghostty_search_new(nullptr, &m_search, m_terminal) != GHOSTTY_SUCCESS)
        return;
    const QByteArray needle = text.toUtf8();
    const GhosttyString value{reinterpret_cast<const uint8_t *>(needle.constData()), size_t(needle.size())};
    ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_NEEDLE, &value);
    ghostty_search_run(m_search);
    m_searchText = text;
    // "Next" walks from the newest output upward into history.
    ghostty_search_select_next(m_search);
    refreshSearch();
    Q_EMIT searchChanged();
}

void TerminalView::searchOlder()
{
    if (!m_search)
        return;
    ghostty_search_select_next(m_search);
    refreshSearch();
}

void TerminalView::searchNewer()
{
    if (!m_search)
        return;
    ghostty_search_select_prev(m_search);
    refreshSearch();
}

void TerminalView::clearSearch()
{
    if (!m_search && m_searchText.isEmpty())
        return;
    ghostty_search_free(m_search);
    m_search = nullptr;
    m_searchTimer->stop();
    m_searchText.clear();
    m_searchTotal = 0;
    m_searchIndex = -1;
    requestRepaint();
    Q_EMIT searchChanged();
}

void TerminalView::refreshSearch()
{
    if (!m_search)
        return;
    // Bounded progress (~4 ms) so a long scrollback never blocks the UI;
    // the rest continues from the event loop until the search is complete.
    QElapsedTimer budget;
    budget.start();
    bool complete = false;
    while (!complete && budget.elapsed() < 4) {
        for (int i = 0; i < 32; ++i) {
            GhosttySearchStatus status = GHOSTTY_SEARCH_STATUS_COMPLETE;
            ghostty_search_tick(m_search, &status);
            if (status == GHOSTTY_SEARCH_STATUS_COMPLETE) {
                complete = true;
                break;
            }
            if (status == GHOSTTY_SEARCH_STATUS_FEED_REQUIRED)
                ghostty_search_feed(m_search);
        }
    }
    if (complete)
        m_searchTimer->stop();
    else if (!m_searchTimer->isActive())
        m_searchTimer->start();
    size_t total = 0;
    size_t index = 0;
    ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total);
    const bool hasIndex = ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS;
    const int newTotal = int(total);
    const int newIndex = hasIndex ? int(index) : -1;
    const bool changed = newTotal != m_searchTotal || newIndex != m_searchIndex;
    if (changed) {
        m_searchTotal = newTotal;
        m_searchIndex = newIndex;
        Q_EMIT searchChanged();
    }
    refreshScrollState();
    // Match highlights are drawn by paint(); background progress through
    // the scrollback does not need a frame unless something changed.
    if (changed || complete)
        requestRepaint();
}

// --- links & autoscroll ---------------------------------------------------------------------------

QString TerminalView::viewportRowText(int row, std::vector<int> *columns) const
{
    QString text;
    if (row < 0 || row >= m_rows)
        return text;
    ghostty_render_state_update(m_hitState, m_terminal);
    GhosttyRenderStateRowIterator rows = nullptr;
    GhosttyRenderStateRowCells cells = nullptr;
    ghostty_render_state_row_iterator_new(nullptr, &rows);
    ghostty_render_state_row_cells_new(nullptr, &cells);
    ghostty_render_state_get(m_hitState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rows);
    for (int current = 0; ghostty_render_state_row_iterator_next(rows); ++current) {
        if (current != row)
            continue;
        ghostty_render_state_row_get(rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells);
        for (int column = 0; ghostty_render_state_row_cells_next(cells); ++column) {
            uint32_t codepoints[16];
            GhosttyCodepointBuffer graphemes{codepoints, 16, 0};
            ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &graphemes);
            GhosttyCell raw = 0;
            GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
            if (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS)
                ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
            if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL)
                continue;
            const size_t count = qMin(graphemes.len, graphemes.cap);
            if (count == 0) {
                text += u' ';
                columns->push_back(column);
            }
            for (size_t i = 0; i < count; ++i) {
                const char32_t cp = char32_t(codepoints[i]);
                const QString piece = QString::fromUcs4(&cp, 1);
                text += piece;
                for (qsizetype k = 0; k < piece.size(); ++k)
                    columns->push_back(column);
            }
        }
        break;
    }
    ghostty_render_state_row_cells_free(cells);
    ghostty_render_state_row_iterator_free(rows);
    return text;
}

TerminalView::Link TerminalView::findLink(const QPointF &position) const
{
    Link link;
    if (m_columns <= 0 || m_rows <= 0)
        return link;
    const int row = int((position.y() - m_padding) / m_cellHeight);
    const int column = int((position.x() - m_padding) / m_cellWidth);
    std::vector<int> columns;
    const QString text = viewportRowText(row, &columns);
    static const QRegularExpression urlPattern(QStringLiteral(R"((?:https?|ftp|file)://[^\s<>"'`│┃║]+)"));
    for (auto it = urlPattern.globalMatch(text); it.hasNext();) {
        const QRegularExpressionMatch match = it.next();
        QString url = match.captured();
        qsizetype length = url.size();
        while (length > 0 && QStringLiteral(".,;:!?)]}'\"").contains(url.at(length - 1)))
            --length;
        url.truncate(length);
        if (url.size() < 8)
            continue;
        const qsizetype first = match.capturedStart();
        const qsizetype last = first + url.size() - 1;
        if (size_t(last) >= columns.size())
            continue;
        if (column >= columns[size_t(first)] && column <= columns[size_t(last)]) {
            link.row = row;
            link.startColumn = columns[size_t(first)];
            link.endColumn = columns[size_t(last)];
            link.url = url;
            break;
        }
    }
    return link;
}

QString TerminalView::linkAt(qreal x, qreal y) const
{
    return findLink(QPointF(x, y)).url;
}

void TerminalView::copyText(const QString &text) const
{
    if (!text.isEmpty())
        QGuiApplication::clipboard()->setText(text);
}

void TerminalView::updateHoveredLink(const QPointF &position, Qt::KeyboardModifiers modifiers)
{
    const Link link = (modifiers & Qt::ControlModifier) ? findLink(position) : Link();
    if (link.url == m_link.url && link.row == m_link.row && link.startColumn == m_link.startColumn)
        return;
    m_link = link;
    setCursor(QCursor(m_link.url.isEmpty() ? Qt::IBeamCursor : Qt::PointingHandCursor));
    requestRepaint();
    Q_EMIT hoveredLinkChanged();
}

void TerminalView::autoscrollTick()
{
    if (!m_selecting) {
        m_autoscrollTimer->stop();
        return;
    }
    GhosttySelectionGestureEvent event = nullptr;
    if (ghostty_selection_gesture_event_new(nullptr, &event, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK)
        != GHOSTTY_SUCCESS)
        return;
    GhosttyPointCoordinate coordinate{};
    coordinate.x = uint16_t(qBound(0, int((m_lastDragPosition.x() - m_padding) / m_cellWidth), qMax(0, m_columns - 1)));
    coordinate.y = uint32_t(m_lastDragPosition.y() < m_padding ? 0 : qMax(0, m_rows - 1));
    GhosttySelectionGestureGeometry geometry{};
    geometry.columns = uint32_t(m_columns);
    geometry.cell_width = uint32_t(qMax(1, qRound(m_cellWidth)));
    geometry.padding_left = uint32_t(qRound(m_padding));
    geometry.screen_height = uint32_t(qMax<qreal>(0, height()));
    const GhosttySurfacePosition surface{m_lastDragPosition.x(), m_lastDragPosition.y()};
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, &coordinate);
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry);
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &surface);
    GhosttySelection selection{};
    const GhosttyResult result = ghostty_selection_gesture_event(m_gesture, m_terminal, event, &selection);
    ghostty_selection_gesture_event_free(event);
    if (result == GHOSTTY_SUCCESS) {
        ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
        setHasSelection(true);
    } else {
        m_autoscrollTimer->stop();
    }
    refreshScrollState();
    requestRepaint();
}
