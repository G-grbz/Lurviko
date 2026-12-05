#pragma once

#include <QQuickPaintedItem>
#include <QVariantList>
#include <QVector>
#include <functional>
#include <optional>

struct BitmapSubtitleCue {
    qint64 startMs;
    qint64 endMs;
    QVariantList rectangles;
};

// An empty optional identifies a non-bitmap track. An empty cue list means a
// bitmap track could not be decoded or has no visible cues.
std::optional<QVector<BitmapSubtitleCue>> readBitmapSubtitles(
    const QString &path, int trackIndex, std::function<bool()> cancelled);

class BitmapSubtitleOverlay : public QQuickPaintedItem
{
    Q_OBJECT
    Q_PROPERTY(QVariantList rectangles READ rectangles WRITE setRectangles NOTIFY rectanglesChanged)

public:
    using QQuickPaintedItem::QQuickPaintedItem;

    QVariantList rectangles() const { return m_rectangles; }
    void setRectangles(const QVariantList &rectangles);
    void paint(QPainter *painter) override;

signals:
    void rectanglesChanged();

private:
    QVariantList m_rectangles;
};
