#import "CVBridge.h"

#include <cmath>
#include <exception>
#include <vector>

// Apple-Header definieren NO/YES, OpenCV benutzt NO als Enum-Namen.
#ifdef NO
#undef NO
#endif
#ifdef YES
#undef YES
#endif
#include <opencv2/core.hpp>
#include <opencv2/dnn.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/objdetect.hpp>

namespace {

constexpr int kEmbeddingLength = 128;
constexpr float kNMSThreshold = 0.3f;
constexpr int kTopK = 5000;
/// Höchstzahl der Durchgänge beim Aufrichten eines Gesichts.
constexpr int kRefinePasses = 3;
/// Unter dieser Restneigung (Bogenmaß, etwa 5°) gilt ein Gesicht als aufrecht.
constexpr double kUprightRoll = 0.09;
constexpr float kRefineScore = 0.7f;
/// Aufrechte, gut sichtbare Gesichter liegen bei etwa 0,95. Darunter könnte das Gesicht gedreht sein:
/// YuNet findet es dann zwar, setzt die Gesichtspunkte aber so, als stünde es aufrecht.
constexpr float kConfidentlyUpright = 0.92f;
constexpr float kRotationAdvantage = 0.02f;

NSString *const kErrorDomain = @"MemoryScan.CVBridge";

void setError(NSError **error, NSInteger code, const char *message) {
    if (error == nullptr) { return; }
    NSString *text = [NSString stringWithUTF8String:message] ?: @"unbekannt";
    *error = [NSError errorWithDomain:kErrorDomain code:code userInfo:@{NSDebugDescriptionErrorKey : text}];
}

std::vector<uchar> bytes(NSData *data) {
    const auto *start = static_cast<const uchar *>(data.bytes);
    return std::vector<uchar>(start, start + data.length);
}

/// Blendet einen vorhandenen Puffer ohne Kopie als Mat ein. OpenCV liest hier nur.
cv::Mat wrap(const uint8_t *pixels, NSInteger width, NSInteger height, NSInteger bytesPerRow) {
    if (pixels == nullptr || width <= 0 || height <= 0 || bytesPerRow < width * 4) {
        CV_Error(cv::Error::StsBadArg, "ungültiger Bildpuffer");
    }
    return cv::Mat(static_cast<int>(height), static_cast<int>(width), CV_8UC4,
                   const_cast<uint8_t *>(pixels), static_cast<size_t>(bytesPerRow));
}

cv::Point2f landmarkCenter(const cv::Mat &row) {
    cv::Point2f center(0, 0);
    for (int i = 0; i < 5; ++i) { center += cv::Point2f(row.at<float>(0, 4 + 2 * i), row.at<float>(0, 5 + 2 * i)); }
    return center * 0.2f;
}

/// Neigung der Augenlinie im Bogenmaß, 0 bei aufrechtem Gesicht.
double rollOf(const cv::Mat &row) {
    return std::atan2(row.at<float>(0, 7) - row.at<float>(0, 5), row.at<float>(0, 6) - row.at<float>(0, 4));
}

}  // namespace

@implementation MSFaceEngine {
    cv::Ptr<cv::FaceDetectorYN> _detector;
    cv::Ptr<cv::FaceRecognizerSF> _recognizer;
}

+ (void)initialize {
    if (self == [MSFaceEngine class]) {
        // Parallelisiert wird über Bilder, nicht innerhalb eines Bildes.
        cv::setNumThreads(1);
        // Fehler kommen als Exception an. OpenCV soll nichts auf stderr schreiben.
        cv::redirectError([](int, const char *, const char *, const char *, int, void *) { return 0; });
    }
}

+ (NSString *)openCVVersion {
    return [NSString stringWithUTF8String:cv::getVersionString().c_str()];
}

+ (NSInteger)embeddingLength {
    return kEmbeddingLength;
}

- (instancetype)initWithDetectorModel:(NSData *)detector
                      recognizerModel:(NSData *)recognizer
                                error:(NSError **)error {
    self = [super init];
    if (self == nil) { return nil; }
    try {
        const std::vector<uchar> none;
        _detector = cv::FaceDetectorYN::create("onnx", bytes(detector), none, cv::Size(320, 320), 0.6f,
                                               kNMSThreshold, kTopK, cv::dnn::DNN_BACKEND_OPENCV,
                                               cv::dnn::DNN_TARGET_CPU);
        _recognizer = cv::FaceRecognizerSF::create("onnx", bytes(recognizer), none,
                                                   cv::dnn::DNN_BACKEND_OPENCV, cv::dnn::DNN_TARGET_CPU);
    } catch (const std::exception &e) {
        setError(error, 1, e.what());
        return nil;
    }
    return self;
}

- (NSData *)detectFacesInBGRA:(const uint8_t *)pixels
                        width:(NSInteger)width
                       height:(NSInteger)height
                  bytesPerRow:(NSInteger)bytesPerRow
                        scale:(double)scale
               scoreThreshold:(float)scoreThreshold
                        error:(NSError **)error {
    try {
        const cv::Mat bgra = wrap(pixels, width, height, bytesPerRow);
        cv::Mat scaled;
        if (scale > 0 && scale < 1) {
            const cv::Size size(std::max(1, static_cast<int>(std::lround(width * scale))),
                                std::max(1, static_cast<int>(std::lround(height * scale))));
            cv::resize(bgra, scaled, size, 0, 0, cv::INTER_AREA);
        } else {
            scaled = bgra;
        }
        cv::Mat bgr;
        cv::cvtColor(scaled, bgr, cv::COLOR_BGRA2BGR);

        _detector->setInputSize(bgr.size());
        _detector->setScoreThreshold(scoreThreshold);
        cv::Mat faces;
        _detector->detect(bgr, faces);

        const double fx = static_cast<double>(width) / bgr.cols;
        const double fy = static_cast<double>(height) / bgr.rows;
        std::vector<MSRawFace> result;
        result.reserve(static_cast<size_t>(faces.rows));
        for (int row = 0; row < faces.rows; ++row) {
            const float *f = faces.ptr<float>(row);
            bool finite = true;
            for (int i = 0; i < 15; ++i) { finite = finite && std::isfinite(f[i]); }
            if (!finite || f[2] <= 0 || f[3] <= 0) { continue; }
            const auto point = [&](int i) { return CGPointMake(f[i] * fx, f[i + 1] * fy); };
            MSRawFace face;
            face.box = CGRectMake(f[0] * fx, f[1] * fy, f[2] * fx, f[3] * fy);
            face.landmarks = {point(4), point(6), point(8), point(10), point(12)};
            face.confidence = f[14];
            result.push_back(face);
        }
        return [NSData dataWithBytes:result.data() length:result.size() * sizeof(MSRawFace)];
    } catch (const std::exception &e) {
        setError(error, 2, e.what());
        return nil;
    }
}

/// Schneidet ein Quadrat um `center` aus, dreht es um `angle` und sucht darin das mittige Gesicht.
/// Liefert dessen Konfidenz oder 0, wenn keines gefunden wurde.
- (float)findFaceIn:(const cv::Mat &)bgr
             center:(cv::Point2f)center
              angle:(double)angle
           faceSize:(double)faceSize
               crop:(cv::Mat &)crop
                row:(cv::Mat &)row {
    constexpr int side = 320;
    const double zoom = std::min(4.0, 150.0 / std::max(1.0, faceSize));
    cv::Mat transform = cv::getRotationMatrix2D(center, angle * 180.0 / CV_PI, zoom);
    transform.at<double>(0, 2) += side / 2.0 - center.x;
    transform.at<double>(1, 2) += side / 2.0 - center.y;
    cv::warpAffine(bgr, crop, transform, cv::Size(side, side), cv::INTER_LINEAR);

    _detector->setInputSize(crop.size());
    _detector->setScoreThreshold(kRefineScore);
    cv::Mat faces;
    _detector->detect(crop, faces);

    // Das Gesicht muss in der Mitte liegen, sonst wäre es das eines Nachbarn.
    double nearest = side * 0.2;
    float confidence = 0;
    for (int i = 0; i < faces.rows; ++i) {
        const float *f = faces.ptr<float>(i);
        const double distance = std::hypot(f[0] + f[2] / 2 - side / 2.0, f[1] + f[3] / 2 - side / 2.0);
        if (std::isfinite(distance) && distance < nearest) {
            nearest = distance;
            row = faces.row(i).clone();
            confidence = f[14];
        }
    }
    return confidence;
}

/// Richtet ein Gesicht auf und vermisst es neu, bis es gerade steht. Ergebnis: Ausschnitt, Gesichtspunkte, Konfidenz.
- (float)straighten:(cv::Mat &)bgr row:(cv::Mat &)row faceSize:(double)faceSize startAngle:(double)startAngle {
    float confidence = 0;
    double angle = startAngle;
    cv::Point2f center = landmarkCenter(row);
    for (int pass = 0; pass < kRefinePasses; ++pass) {
        cv::Mat crop, found;
        const float score = [self findFaceIn:bgr center:center angle:angle faceSize:faceSize crop:crop row:found];
        if (score <= 0) { break; }
        bgr = crop;
        row = found;
        confidence = score;
        faceSize = std::max(found.at<float>(0, 2), found.at<float>(0, 3));
        center = landmarkCenter(found);
        angle = rollOf(found);
        if (std::abs(angle) < kUprightRoll) { break; }
    }
    return confidence;
}

- (NSData *)embeddingForBGRA:(const uint8_t *)pixels
                       width:(NSInteger)width
                      height:(NSInteger)height
                 bytesPerRow:(NSInteger)bytesPerRow
                        face:(MSRawFace)face
                     quality:(MSFaceQuality *)quality
                       error:(NSError **)error {
    try {
        const cv::Mat bgra = wrap(pixels, width, height, bytesPerRow);

        // Ausschnitt mit Rand, damit nicht das ganze Bild umgewandelt werden muss.
        const double margin = std::max(face.box.size.width, face.box.size.height);
        const cv::Rect wanted(static_cast<int>(std::floor(face.box.origin.x - margin)),
                              static_cast<int>(std::floor(face.box.origin.y - margin)),
                              static_cast<int>(std::ceil(face.box.size.width + 2 * margin)),
                              static_cast<int>(std::ceil(face.box.size.height + 2 * margin)));
        const cv::Rect region = wanted & cv::Rect(0, 0, bgra.cols, bgra.rows);
        if (region.empty()) { CV_Error(cv::Error::StsBadArg, "Gesicht liegt außerhalb des Bildes"); }
        cv::Mat bgr;
        cv::cvtColor(bgra(region), bgr, cv::COLOR_BGRA2BGR);

        cv::Point2d points[5] = {
            {face.landmarks.rightEye.x, face.landmarks.rightEye.y},
            {face.landmarks.leftEye.x, face.landmarks.leftEye.y},
            {face.landmarks.noseTip.x, face.landmarks.noseTip.y},
            {face.landmarks.rightMouthCorner.x, face.landmarks.rightMouthCorner.y},
            {face.landmarks.leftMouthCorner.x, face.landmarks.leftMouthCorner.y},
        };

        // alignCrop interpoliert bilinear. Große Gesichter vorher verkleinern, sonst entsteht Aliasing.
        const double target = 224.0;
        const double shrink = std::min(1.0, target / std::max(face.box.size.width, face.box.size.height));
        if (shrink < 1.0) {
            cv::Mat smaller;
            cv::resize(bgr, smaller, cv::Size(), shrink, shrink, cv::INTER_AREA);
            bgr = smaller;
        }

        cv::Mat row(1, 15, CV_32FC1, cv::Scalar(0));
        for (int i = 0; i < 5; ++i) {
            row.at<float>(0, 4 + 2 * i) = static_cast<float>((points[i].x - region.x) * shrink);
            row.at<float>(0, 5 + 2 * i) = static_cast<float>((points[i].y - region.y) * shrink);
        }

        // Gesichtspunkte aus dem Gesamtbild sind bei geneigten, sehr kleinen oder sehr großen Gesichtern ungenau.
        // Deshalb jedes Gesicht auf einheitliche Größe bringen, aufrichten und dort neu vermessen.
        const double faceSize = shrink * std::max(face.box.size.width, face.box.size.height);
        const cv::Mat region_bgr = bgr;
        float confidence = [self straighten:bgr row:row faceSize:faceSize startAngle:rollOf(row)];

        if (confidence < kConfidentlyUpright) {
            const cv::Point2f center(static_cast<float>((CGRectGetMidX(face.box) - region.x) * shrink),
                                     static_cast<float>((CGRectGetMidY(face.box) - region.y) * shrink));
            float best = confidence + kRotationAdvantage;
            double bestAngle = 0;
            for (const double angle : {CV_PI / 2, CV_PI, -CV_PI / 2}) {
                cv::Mat crop, found;
                const float score = [self findFaceIn:region_bgr center:center angle:angle faceSize:faceSize crop:crop row:found];
                if (score > best) {
                    best = score;
                    bestAngle = angle;
                }
            }
            if (bestAngle != 0) {
                cv::Mat crop, found;
                [self findFaceIn:region_bgr center:center angle:bestAngle faceSize:faceSize crop:crop row:found];
                const double size = std::max(found.at<float>(0, 2), found.at<float>(0, 3));
                const float score = [self straighten:crop row:found faceSize:size startAngle:rollOf(found)];
                bgr = crop;
                row = found;
                confidence = std::max(best, score);
            }
        }

        cv::Mat aligned;
        _recognizer->alignCrop(bgr, row, aligned);

        cv::Mat gray, laplacian;
        cv::cvtColor(aligned, gray, cv::COLOR_BGR2GRAY);
        cv::Laplacian(gray, laplacian, CV_64F);
        cv::Scalar mean, deviation;
        cv::meanStdDev(laplacian, mean, deviation);
        quality->sharpness = deviation[0] * deviation[0];
        quality->brightness = cv::mean(gray)[0];
        quality->confidence = std::max(face.confidence, confidence);
        const cv::Point2f rightEye(row.at<float>(0, 4), row.at<float>(0, 5)), leftEye(row.at<float>(0, 6), row.at<float>(0, 7));
        const cv::Point2f nose(row.at<float>(0, 8), row.at<float>(0, 9)), eyes = leftEye - rightEye;
        const float eyeDistance = eyes.dot(eyes);
        // Position der Nase entlang der Augenlinie: 0 = mittig, 0,5 = unter einem Auge.
        quality->yawRatio = eyeDistance > 0 ? std::abs((nose - (rightEye + leftEye) * 0.5f).dot(eyes) / eyeDistance) : 1;

        cv::Mat feature;
        _recognizer->feature(aligned, feature);
        if (feature.total() != kEmbeddingLength || feature.type() != CV_32FC1) {
            CV_Error(cv::Error::StsUnmatchedSizes, "unerwartete Embedding-Länge");
        }
        cv::Mat flat = feature.reshape(1, 1).clone();
        const double length = cv::norm(flat, cv::NORM_L2);
        if (!std::isfinite(length) || length < 1e-6) {
            CV_Error(cv::Error::StsOutOfRange, "ungültiges Embedding");
        }
        flat /= length;
        return [NSData dataWithBytes:flat.ptr<float>(0) length:kEmbeddingLength * sizeof(float)];
    } catch (const std::exception &e) {
        setError(error, 3, e.what());
        return nil;
    }
}

@end
