// Standalone window for the embedded terminal widget.
//
//   ./build/lurviko-terminal-preview                # interactive
//   ./build/lurviko-terminal-preview --screenshot out.png [--light] [--script "cmd"]...
//
// Screenshot mode runs the given commands in a fresh shell, waits for the
// output to settle and saves the window to a PNG.

#include "terminal/terminalview.h"

#include <QCommandLineParser>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickView>
#include <QTimer>

int main(int argc, char **argv)
{
    QGuiApplication app(argc, argv);
    QCoreApplication::setApplicationVersion(QStringLiteral("preview"));

    QCommandLineParser parser;
    QCommandLineOption screenshot(QStringLiteral("screenshot"), QStringLiteral("Save a PNG and quit."),
                                  QStringLiteral("file"));
    QCommandLineOption light(QStringLiteral("light"), QStringLiteral("Light theme colors."));
    QCommandLineOption script(QStringLiteral("script"), QStringLiteral("Command to run (repeatable)."),
                              QStringLiteral("command"));
    QCommandLineOption directory(QStringLiteral("directory"), QStringLiteral("Start directory."),
                                 QStringLiteral("path"));
    parser.addOptions({screenshot, light, script, directory});
    parser.addHelpOption();
    parser.process(app);

    qmlRegisterType<TerminalView>("Lurviko.Backend", 1, 0, "TerminalView");

    const bool isLight = parser.isSet(light);
    QQuickView view;
    view.setResizeMode(QQuickView::SizeRootObjectToView);
    view.setColor(isLight ? QColor(0xF5, 0xF7, 0xFB) : QColor(0x0B, 0x10, 0x1D));
    view.setInitialProperties({{QStringLiteral("light"), isLight},
                               {QStringLiteral("startDirectory"), parser.value(directory)}});
    view.loadFromModule("LurvikoTerminalPreview", "Preview");
    if (view.status() != QQuickView::Ready)
        return 1;
    view.resize(980, 560);
    view.show();

    auto *terminal = view.rootObject()->findChild<TerminalView *>(QStringLiteral("terminal"));
    if (!terminal)
        return 2;
    QObject::connect(terminal, &TerminalView::finished, &app, [&] {
        if (!parser.isSet(screenshot))
            app.quit();
    });

    if (parser.isSet(screenshot)) {
        const QStringList commands = parser.values(script);
        int delay = 700;
        for (const QString &command : commands) {
            QTimer::singleShot(delay, terminal, [terminal, command] { terminal->sendText(command + u'\r'); });
            delay += 450;
        }
        QTimer::singleShot(delay + 900, &app, [&] {
            const bool ok = view.grabWindow().save(parser.value(screenshot));
            app.exit(ok ? 0 : 3);
        });
    }
    return app.exec();
}
