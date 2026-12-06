#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const ASArchiveSafeErrorDomain;

typedef NS_ENUM(NSInteger, ASArchiveSafeErrorCode) {
    ASArchiveSafeErrorInvalid = 1,
    ASArchiveSafeErrorWrite = 7,
    ASArchiveSafeErrorDiskFull = 8,
    ASArchiveSafeErrorCancelled = 11,
    ASArchiveSafeErrorUnsafePath = 12,
    ASArchiveSafeErrorConflict = 13,
    ASArchiveSafeErrorUnsupportedLink = 14,
    ASArchiveSafeErrorAmbiguousPath = 18,
};

typedef BOOL (^ASArchiveCancellationCheck)(void);

FOUNDATION_EXPORT NSArray<NSString *> * _Nullable ASValidatedComponents(NSString *path, NSError **error);
FOUNDATION_EXPORT NSString *ASCanonicalPathKey(NSString *path);
FOUNDATION_EXPORT int ASOpenRootDirectory(NSURL *url, BOOL create, NSError **error);
FOUNDATION_EXPORT int ASWalkDirectory(int parent, NSArray<NSString *> *parts, BOOL create, NSError **error);
FOUNDATION_EXPORT BOOL ASOutputExists(int root, NSArray<NSString *> *parts, BOOL directory,
                                      BOOL *exists, NSError **error);
FOUNDATION_EXPORT NSString * _Nullable ASCreateTemporaryDirectory(NSError **error);
FOUNDATION_EXPORT BOOL ASPublishVerifiedFile(NSString *source, int root, NSArray<NSString *> *parts,
                                             NSInteger policy, NSDate * _Nullable modificationDate,
                                             ASArchiveCancellationCheck cancellationCheck,
                                             NSError **error);

NS_ASSUME_NONNULL_END
