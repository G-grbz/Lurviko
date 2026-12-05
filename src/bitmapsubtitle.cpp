#include "bitmapsubtitle.h"

#include <QFile>
#include <QImage>
#include <QPainter>
#include <QSize>
#include <algorithm>
#include <cstring>
#include <limits>
#include <memory>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
}

namespace {
constexpr qint64 maxBitmapBytes = 256 * 1024 * 1024;
constexpr qint64 maxCues = 32000;
constexpr auto openEnded = std::numeric_limits<qint64>::max();
constexpr AVRational milliseconds{1, 1000};

struct Decoder {
    AVFormatContext *format = nullptr;
    AVCodecContext *codec = nullptr;
    AVPacket *packet = nullptr;
    AVSubtitle subtitle{};

    ~Decoder()
    {
        avsubtitle_free(&subtitle);
        av_packet_free(&packet);
        avcodec_free_context(&codec);
        avformat_close_input(&format);
    }
};

bool isBitmapCodec(AVCodecID codec)
{
    return codec == AV_CODEC_ID_HDMV_PGS_SUBTITLE || codec == AV_CODEC_ID_DVD_SUBTITLE
        || codec == AV_CODEC_ID_DVB_SUBTITLE || codec == AV_CODEC_ID_XSUB;
}

QImage indexedImage(const AVSubtitleRect &rect)
{
    if (rect.type != SUBTITLE_BITMAP || !rect.data[0] || !rect.data[1]
        || rect.w <= 0 || rect.h <= 0 || rect.linesize[0] < rect.w
        || rect.nb_colors <= 0 || rect.nb_colors > 256)
        return {};

    QImage image(rect.w, rect.h, QImage::Format_Indexed8);
    if (image.isNull())
        return {};
    QList<QRgb> palette(256, 0);
    std::memcpy(palette.data(), rect.data[1], rect.nb_colors * sizeof(QRgb));
    image.setColorTable(palette);
    for (int row = 0; row < rect.h; ++row)
        std::memcpy(image.scanLine(row), rect.data[0] + qsizetype(row) * rect.linesize[0], rect.w);
    return image;
}
}

std::optional<QVector<BitmapSubtitleCue>> readBitmapSubtitles(
    const QString &path, int trackIndex, std::function<bool()> cancelled)
{
    Decoder reader;
    reader.format = avformat_alloc_context();
    if (!reader.format)
        return std::nullopt;
    reader.format->interrupt_callback = {
        [](void *state) { return int((*static_cast<const std::function<bool()> *>(state))()); },
        &cancelled
    };
    // The viewer accepts local paths. Keep the demuxer on the file protocol,
    // including any references it finds inside the container.
    AVDictionary *options = nullptr;
    av_dict_set(&options, "protocol_whitelist", "file", 0);
    const int opened = avformat_open_input(&reader.format, QFile::encodeName(path).constData(), nullptr, &options);
    av_dict_free(&options);
    if (opened < 0)
        return std::nullopt;

    AVStream *track = nullptr;
    QSize videoSize;
    for (unsigned int i = 0; i < reader.format->nb_streams; ++i) {
        auto *stream = reader.format->streams[i];
        const auto *parameters = stream->codecpar;
        if (parameters->codec_type == AVMEDIA_TYPE_SUBTITLE && trackIndex-- == 0) {
            track = stream;
        } else if (parameters->codec_type == AVMEDIA_TYPE_VIDEO
                   && !(stream->disposition & AV_DISPOSITION_ATTACHED_PIC) && videoSize.isEmpty()) {
            videoSize = QSize(parameters->width, parameters->height);
        }
    }
    if (!track || !isBitmapCodec(track->codecpar->codec_id))
        return std::nullopt;

    QVector<BitmapSubtitleCue> cues;
    // Derive the same timeline origin as the playback demuxer before skipping
    // the other streams.
    avformat_find_stream_info(reader.format, nullptr);
    for (unsigned int i = 0; i < reader.format->nb_streams; ++i) {
        if (reader.format->streams[i] != track)
            reader.format->streams[i]->discard = AVDISCARD_ALL;
    }
    const auto *decoder = avcodec_find_decoder(track->codecpar->codec_id);
    reader.codec = decoder ? avcodec_alloc_context3(decoder) : nullptr;
    reader.packet = av_packet_alloc();
    if (!reader.codec || !reader.packet
        || avcodec_parameters_to_context(reader.codec, track->codecpar) < 0)
        return cues;
    reader.codec->pkt_timebase = track->time_base;
    if (avcodec_open2(reader.codec, decoder, nullptr) < 0)
        return cues;

    const qint64 origin = reader.format->start_time == AV_NOPTS_VALUE ? 0
        : av_rescale_q(reader.format->start_time, AV_TIME_BASE_Q, milliseconds);
    qint64 imageBytes = 0;
    while (!cancelled() && av_read_frame(reader.format, reader.packet) >= 0) {
        auto &subtitle = reader.subtitle;
        const qint64 packetPts = reader.packet->pts;
        const qint64 packetDuration = reader.packet->duration;
        int ready = 0;
        if (reader.packet->stream_index == track->index)
            avcodec_decode_subtitle2(reader.codec, &subtitle, &ready, reader.packet);
        av_packet_unref(reader.packet);
        if (ready && (subtitle.pts != AV_NOPTS_VALUE || packetPts != AV_NOPTS_VALUE)) {
            const qint64 timestamp = subtitle.pts == AV_NOPTS_VALUE
                ? av_rescale_q(packetPts, track->time_base, milliseconds)
                : av_rescale_q(subtitle.pts, AV_TIME_BASE_Q, milliseconds);
            const qint64 base = timestamp - origin;
            const qint64 start = base + subtitle.start_display_time;
            const qint64 end = subtitle.end_display_time != UINT32_MAX
                && subtitle.end_display_time > subtitle.start_display_time
                ? base + subtitle.end_display_time
                : packetDuration > 0 ? base + av_rescale_q(packetDuration, track->time_base, milliseconds)
                                     : openEnded;
            QSize canvas(reader.codec->width, reader.codec->height);
            if (canvas.isEmpty())
                canvas = videoSize;

            BitmapSubtitleCue cue{start, end, {}};
            for (unsigned int i = 0; i < subtitle.num_rects && !canvas.isEmpty(); ++i) {
                if (!subtitle.rects[i])
                    continue;
                const auto &rect = *subtitle.rects[i];
                if (qint64(rect.w) * rect.h > maxBitmapBytes - imageBytes)
                    return QVector<BitmapSubtitleCue>{};
                const QImage image = indexedImage(rect);
                if (image.isNull())
                    continue;
                imageBytes += image.sizeInBytes() + 256 * sizeof(QRgb);
                const QRectF bounds(qreal(rect.x) / canvas.width(), qreal(rect.y) / canvas.height(),
                                    qreal(rect.w) / canvas.width(), qreal(rect.h) / canvas.height());
                cue.rectangles.append(QVariantMap{{QStringLiteral("bounds"), bounds},
                                                  {QStringLiteral("image"), image}});
            }
            // Empty display sets clear an earlier bitmap at this timestamp.
            cues.append(std::move(cue));
            if (cues.size() > maxCues)
                return QVector<BitmapSubtitleCue>{};
        }
        avsubtitle_free(&subtitle);
    }
    if (cancelled())
        return QVector<BitmapSubtitleCue>{};

    std::stable_sort(cues.begin(), cues.end(), [](const auto &a, const auto &b) { return a.startMs < b.startMs; });
    for (qsizetype i = 1; i < cues.size(); ++i)
        cues[i - 1].endMs = std::min(cues[i - 1].endMs, cues[i].startMs);
    cues.removeIf([](const auto &cue) { return cue.rectangles.isEmpty() || cue.startMs >= cue.endMs; });
    return cues;
}

void BitmapSubtitleOverlay::setRectangles(const QVariantList &rectangles)
{
    if (m_rectangles == rectangles)
        return;
    m_rectangles = rectangles;
    update();
    emit rectanglesChanged();
}

void BitmapSubtitleOverlay::paint(QPainter *painter)
{
    painter->setRenderHint(QPainter::SmoothPixmapTransform);
    for (const auto &value : m_rectangles) {
        const auto rectangle = value.toMap();
        const auto bounds = rectangle.value(QStringLiteral("bounds")).toRectF();
        painter->drawImage(QRectF(bounds.x() * width(), bounds.y() * height(),
                                  bounds.width() * width(), bounds.height() * height()),
                           rectangle.value(QStringLiteral("image")).value<QImage>());
    }
}
