#pragma once

#include <QObject>
#include <QStringList>
#include <QVariantList>

// Always compiled, with or without libghostty-vt, so main.cpp (and the test
// harnesses that copy its includes) never need the engine headers.
namespace LurvikoTerminal {
// Registers Lurviko.Backend.TerminalView when the embedded terminal was built,
// and the TerminalSupport singleton in every build.
void registerQmlTypes();
}

// What the terminal settings can offer on this system.
class TerminalSupport : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(QStringList monospaceFamilies READ monospaceFamilies CONSTANT)
    Q_PROPERTY(QVariantList shells READ shells CONSTANT)
    Q_PROPERTY(QString defaultShell READ defaultShell CONSTANT)
    Q_PROPERTY(QString defaultMonospaceFamily READ defaultMonospaceFamily CONSTANT)

public:
    explicit TerminalSupport(QObject *parent = nullptr);

    bool available() const;
    QStringList monospaceFamilies() const;
    // [{ path, name }] for bash, zsh, fish and anything else in /etc/shells.
    QVariantList shells() const;
    QString defaultShell() const;
    QString defaultMonospaceFamily() const;

private:
    mutable QStringList m_families;
};
