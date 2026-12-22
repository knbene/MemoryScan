#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Fünf Gesichtspunkte in Bildkoordinaten (Ursprung oben links).
/// Reihenfolge wie bei YuNet: rechtes Auge, linkes Auge, Nase, rechter und linker Mundwinkel.
typedef struct {
    CGPoint rightEye;
    CGPoint leftEye;
    CGPoint noseTip;
    CGPoint rightMouthCorner;
    CGPoint leftMouthCorner;
} MSFaceLandmarks;

typedef struct {
    CGRect box;
    MSFaceLandmarks landmarks;
    float confidence;
} MSRawFace;

/// Messwerte des aufgerichteten Gesichts.
typedef struct {
    /// Laplace-Varianz des 112×112-Ausschnitts.
    double sharpness;
    /// Mittlere Helligkeit, 0–255.
    double brightness;
    /// Detektionskonfidenz nach dem Aufrichten.
    float confidence;
    /// Seitliche Lage der Nase relativ zum Augenabstand, 0 = frontal.
    double yawRatio;
} MSFaceQuality;

/// Kapselt YuNet und SFace. Eine Instanz ist NICHT threadsicher:
/// Jeder Worker braucht seine eigene.
@interface MSFaceEngine : NSObject

@property (class, nonatomic, readonly) NSString *openCVVersion;
/// Länge eines Embeddings (Anzahl float-Werte).
@property (class, nonatomic, readonly) NSInteger embeddingLength;

- (nullable instancetype)initWithDetectorModel:(NSData *)detector
                               recognizerModel:(NSData *)recognizer
                                         error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Findet Gesichter in einem BGRA-Bild. `scale` verkleinert das Bild vorher (0 < scale <= 1).
/// Ergebnis: NSData mit dicht gepackten MSRawFace, Koordinaten im Originalbild.
- (nullable NSData *)detectFacesInBGRA:(const uint8_t *)pixels
                                 width:(NSInteger)width
                                height:(NSInteger)height
                           bytesPerRow:(NSInteger)bytesPerRow
                                 scale:(double)scale
                        scoreThreshold:(float)scoreThreshold
                                 error:(NSError **)error;

/// Richtet ein Gesicht auf, bringt es auf 112×112 und berechnet ein auf Länge 1 normiertes Embedding.
/// Unsichere Gesichter werden zusätzlich um 90°, 180° und 270° gedreht geprüft.
- (nullable NSData *)embeddingForBGRA:(const uint8_t *)pixels
                                width:(NSInteger)width
                               height:(NSInteger)height
                          bytesPerRow:(NSInteger)bytesPerRow
                                 face:(MSRawFace)face
                              quality:(MSFaceQuality *)quality
                                error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
