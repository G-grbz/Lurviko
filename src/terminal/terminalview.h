#pragma once

#include <QColor>
#include <QElapsedTimer>
#include <QFont>
#include <QPointF>
#include <QQuickPaintedItem>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <ghostty/vt.h>

#include <vector>

class QTimer;
class TerminalPty;

// Embedded terminal: libghostty-vt parses the VT stream and keeps the screen,
// TerminalPty runs the user's shell, and this item draws the grid with
// QPainter and translates keyboard, mouse, IME and clipboard input.
class TerminalView : public QQuickPaintedItem
{
    Q_OBJECT
    Q_PROPERTY(QString initialDirectory READ initialDirectory WRITE setInitialDirectory NOTIFY initialDirectoryChanged)
    Q_PROPERTY(QString currentDirectory READ currentDirectory NOTIFY currentDirectoryChanged)
    Q_PROPERTY(QString title READ title NOTIFY titleChanged)
    Q_PROPERTY(bool running READ isRunning NOTIFY runningChanged)
    Q_PROPERTY(bool autoStart READ autoStart WRITE setAutoStart NOTIFY autoStartChanged)
    Q_PROPERTY(QFont font READ font WRITE setFont NOTIFY fontChanged)
    Q_PROPERTY(QColor backgroundColor READ backgroundColor WRITE setBackgroundColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor foregroundColor READ foregroundColor WRITE setForegroundColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor cursorColor READ cursorColor WRITE setCursorColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor selectionColor READ selectionColor WRITE setSelectionColor NOTIFY colorsChanged)
    Q_PROPERTY(qreal padding READ padding WRITE setPadding NOTIFY paddingChanged)
    Q_PROPERTY(QStringList passthroughShortcuts READ passthroughShortcuts WRITE setPassthroughShortcuts NOTIFY passthroughShortcutsChanged)
    Q_PROPERTY(int columns READ columns NOTIFY gridSizeChanged)
    Q_PROPERTY(int rows READ rows NOTIFY gridSizeChanged)
    Q_PROPERTY(bool hasSelection READ hasSelection NOTIFY selectionChanged)
    Q_PROPERTY(qreal scrollPosition READ scrollPosition NOTIFY scrollChanged)
    Q_PROPERTY(qreal scrollSize READ scrollSize NOTIFY scrollChanged)
    Q_PROPERTY(bool scrolledBack READ scrolledBack NOTIFY scrollChanged)
    Q_PROPERTY(bool shellIdle READ shellIdle NOTIFY shellIdleChanged)
    Q_PROPERTY(qreal backgroundOpacity READ backgroundOpacity WRITE setBackgroundOpacity NOTIFY colorsChanged)
    Q_PROPERTY(QVariantList ansiPalette READ ansiPalette WRITE setAnsiPalette NOTIFY colorsChanged)
    Q_PROPERTY(int scrollbackLines READ scrollbackLines WRITE setScrollbackLines NOTIFY scrollbackLinesChanged)
    Q_PROPERTY(QString shellProgram READ shellProgram WRITE setShellProgram NOTIFY shellProgramChanged)
    Q_PROPERTY(QVariantMap actionShortcuts READ actionShortcuts WRITE setActionShortcuts NOTIFY actionShortcutsChanged)
    Q_PROPERTY(QString searchText READ searchText NOTIFY searchChanged)
    Q_PROPERTY(int searchMatchCount READ searchMatchCount NOTIFY searchChanged)
    Q_PROPERTY(int searchMatchIndex READ searchMatchIndex NOTIFY searchChanged)
    Q_PROPERTY(QString hoveredLink READ hoveredLink NOTIFY hoveredLinkChanged)

public:
    explicit TerminalView(QQuickItem *parent = nullptr);
    ~TerminalView() override;

    void paint(QPainter *painter) override;

    QString initialDirectory() const { return m_initialDirectory; }
    void setInitialDirectory(const QString &directory);
    QString currentDirectory() const { return m_currentDirectory; }
    QString title() const { return m_title; }
    bool isRunning() const;
    bool autoStart() const { return m_autoStart; }
    void setAutoStart(bool autoStart);
    QFont font() const { return m_font; }
    void setFont(const QFont &font);
    QColor backgroundColor() const { return m_background; }
    void setBackgroundColor(const QColor &color);
    QColor foregroundColor() const { return m_foreground; }
    void setForegroundColor(const QColor &color);
    QColor cursorColor() const { return m_cursor; }
    void setCursorColor(const QColor &color);
    QColor selectionColor() const { return m_selection; }
    void setSelectionColor(const QColor &color);
    qreal padding() const { return m_padding; }
    void setPadding(qreal padding);
    QStringList passthroughShortcuts() const { return m_passthroughShortcuts; }
    void setPassthroughShortcuts(const QStringList &shortcuts);
    int columns() const { return m_columns; }
    int rows() const { return m_rows; }
    bool hasSelection() const { return m_hasSelection; }
    qreal scrollPosition() const { return m_scrollPosition; }
    qreal scrollSize() const { return m_scrollSize; }
    bool scrolledBack() const { return m_scrolledBack; }
    bool shellIdle() const { return m_shellIdle; }
    qreal backgroundOpacity() const { return m_backgroundOpacity; }
    void setBackgroundOpacity(qreal opacity);
    QVariantList ansiPalette() const { return m_ansiPalette; }
    void setAnsiPalette(const QVariantList &palette);
    int scrollbackLines() const { return m_scrollbackLines; }
    void setScrollbackLines(int lines);
    QString shellProgram() const { return m_shellProgram; }
    void setShellProgram(const QString &program);
    QVariantMap actionShortcuts() const { return m_actionShortcuts; }
    void setActionShortcuts(const QVariantMap &shortcuts);
    QString searchText() const { return m_searchText; }
    int searchMatchCount() const { return m_searchTotal; }
    int searchMatchIndex() const { return m_searchIndex; }
    QString hoveredLink() const { return m_link.url; }

    Q_INVOKABLE void start();
    Q_INVOKABLE void restart();
    Q_INVOKABLE void copy();
    Q_INVOKABLE void paste();
    Q_INVOKABLE void selectAll();
    Q_INVOKABLE void clearSelection();
    Q_INVOKABLE void clearScrollback();
    Q_INVOKABLE void scrollToBottom();
    Q_INVOKABLE void scrollTo(qreal position);
    Q_INVOKABLE void sendText(const QString &text);
    // Replaces the shell's current input line with `cd -- <path>` when the
    // shell is idle at its prompt. While a program is running the request is
    // kept (the latest one wins) and applied once the shell is back at its
    // prompt; false is returned then.
    Q_INVOKABLE bool changeDirectory(const QString &path);
    // Name of the program running in the foreground ("" when the shell is
    // idle at its prompt); used to confirm before closing a session.
    Q_INVOKABLE QString foregroundProgram() const;
    Q_INVOKABLE void search(const QString &text);
    Q_INVOKABLE void searchOlder();
    Q_INVOKABLE void searchNewer();
    Q_INVOKABLE void clearSearch();
    // URL shown at an item position ("" if none); used by Ctrl+click and
    // the context menu.
    Q_INVOKABLE QString linkAt(qreal x, qreal y) const;
    Q_INVOKABLE void copyText(const QString &text) const;

Q_SIGNALS:
    void initialDirectoryChanged();
    void currentDirectoryChanged();
    void titleChanged();
    void runningChanged();
    void autoStartChanged();
    void fontChanged();
    void colorsChanged();
    void paddingChanged();
    void passthroughShortcutsChanged();
    void gridSizeChanged();
    void selectionChanged();
    void scrollChanged();
    void shellIdleChanged();
    void bell();
    void finished(int exitCode);
    void contextMenuRequested(qreal x, qreal y);
    void scrollbackLinesChanged();
    void shellProgramChanged();
    void actionShortcutsChanged();
    void searchChanged();
    void hoveredLinkChanged();
    // A terminal shortcut from the "terminal" shortcut group was pressed.
    void actionTriggered(const QString &action);

protected:
    bool event(QEvent *event) override;
    void componentComplete() override;
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    void itemChange(ItemChange change, const ItemChangeData &value) override;
    void updatePolish() override;
    void keyPressEvent(QKeyEvent *event) override;
    void keyReleaseEvent(QKeyEvent *event) override;
    void inputMethodEvent(QInputMethodEvent *event) override;
    QVariant inputMethodQuery(Qt::InputMethodQuery query) const override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void mouseDoubleClickEvent(QMouseEvent *event) override;
    void hoverMoveEvent(QHoverEvent *event) override;
    void wheelEvent(QWheelEvent *event) override;
    void focusInEvent(QFocusEvent *event) override;
    void focusOutEvent(QFocusEvent *event) override;

private:
    // libghostty-vt effect callbacks (userdata = this)
    static void writePtyCallback(GhosttyTerminal, void *userdata, const uint8_t *data, size_t len);
    static void bellCallback(GhosttyTerminal, void *userdata);
    static void titleCallback(GhosttyTerminal, void *userdata);
    static void pwdCallback(GhosttyTerminal, void *userdata);

    void createEngine();
    void applyColors();
    void updateMetrics();
    void updateGridSize();
    void launchShell();
    void feed(const QByteArray &data);
    // Repaint the whole item (style, selection, scrolling, ...).
    void requestRepaint();
    // Repaint after shell output: only changed rows, at most ~30 times per
    // second while output keeps streaming.
    void scheduleOutputRepaint();
    void schedulePolish();
    void emitTitle();
    void writeToPty(const QByteArray &data);
    void refreshScrollState();
    void refreshWorkingDirectory();
    void refreshShellIdle();
    void setHasSelection(bool hasSelection);
    void resetCursorBlink();
    bool handleLocalShortcut(QKeyEvent *event);
    bool isPassthrough(const QKeyEvent *event) const;
    void sendKey(QKeyEvent *event, GhosttyKeyAction action);
    bool mouseTrackingActive(Qt::KeyboardModifiers modifiers) const;
    bool sendMouse(GhosttyMouseAction action, Qt::MouseButton button, const QPointF &position,
                   Qt::KeyboardModifiers modifiers);
    bool gridRefAt(const QPointF &position, GhosttyGridRef *ref) const;
    void selectionGesture(GhosttySelectionGestureEventType type, const QPointF &position);
    QString selectedText() const;
    void pasteText(const QString &text);
    bool modeEnabled(GhosttyMode mode) const;
    QString actionFor(const QKeyEvent *event) const;
    void refreshSearch();
    void autoscrollTick();
    void updateHoveredLink(const QPointF &position, Qt::KeyboardModifiers modifiers);
    struct Link;
    Link findLink(const QPointF &position) const;
    QString viewportRowText(int row, std::vector<int> *columns) const;

    struct Link {
        int row = -1;
        int startColumn = 0;
        int endColumn = -1; // inclusive
        QString url;
    };

    GhosttyTerminal m_terminal = nullptr;
    GhosttyRenderState m_renderState = nullptr;
    GhosttyRenderStateRowIterator m_rowIterator = nullptr;
    GhosttyRenderStateRowCells m_rowCells = nullptr;
    GhosttyKeyEncoder m_keyEncoder = nullptr;
    GhosttyKeyEvent m_keyEvent = nullptr;
    GhosttyMouseEncoder m_mouseEncoder = nullptr;
    GhosttyMouseEvent m_mouseEvent = nullptr;
    GhosttySelectionGesture m_gesture = nullptr;
    GhosttySearch m_search = nullptr;
    GhosttyRenderState m_hitState = nullptr;
    TerminalPty *m_pty = nullptr;

    QString m_initialDirectory;
    QString m_currentDirectory;
    QString m_title;
    QString m_preedit;
    QStringList m_passthroughShortcuts;
    QVariantMap m_actionShortcuts;
    QVariantList m_ansiPalette;
    QString m_shellProgram;
    QString m_searchText;
    QString m_pendingDirectory;
    int m_searchTotal = 0;
    int m_searchIndex = -1;
    int m_scrollbackLines = 10000;
    qreal m_backgroundOpacity = 1.0;
    Link m_link;
    QPointF m_lastDragPosition;
    bool m_autoStart = true;
    bool m_wantStart = false;
    bool m_hasSelection = false;
    bool m_scrolledBack = false;
    bool m_shellIdle = true;
    bool m_cursorBlinkOn = true;
    bool m_selecting = false;
    bool m_fullRepaint = true;
    bool m_cursorDirty = false;
    bool m_scrollStateDirty = false;
    bool m_repaintPending = false;  // a repaint was skipped while hidden
    bool m_polishPending = false;   // polish() called, updatePolish() not run yet
    bool m_renderStateReady = false;
    int m_lastCursorRow = -1;
    qint64 m_lastFeedMs = -1000;
    qint64 m_lastFrameMs = -1000;
    Qt::MouseButtons m_trackedButtons;
    qreal m_scrollPosition = 1.0;
    qreal m_scrollSize = 1.0;
    qreal m_wheelRemainder = 0.0;

    QFont m_font;
    QFont m_fonts[4]; // regular, bold, italic, bold italic
    qreal m_cellWidth = 8;
    qreal m_cellHeight = 16;
    qreal m_ascent = 12;
    qreal m_padding = 6;
    int m_columns = 0;
    int m_rows = 0;

    QColor m_background = QColor(0x12, 0x1c, 0x2d);
    QColor m_foreground = QColor(0xf4, 0xf7, 0xfc);
    QColor m_cursor;
    QColor m_selection = QColor(0x8b, 0x7c, 0xf6, 0x70);

    QTimer *m_blinkTimer = nullptr;
    QTimer *m_directoryTimer = nullptr;
    QTimer *m_autoscrollTimer = nullptr;
    QTimer *m_frameTimer = nullptr;
    QTimer *m_titleTimer = nullptr;
    QTimer *m_searchTimer = nullptr;
    QElapsedTimer m_clock;
};
