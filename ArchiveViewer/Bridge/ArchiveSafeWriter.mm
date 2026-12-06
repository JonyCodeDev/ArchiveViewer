#import "ArchiveSafeWriter.h"

#include <cerrno>
#include <cmath>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

NSErrorDomain const ASArchiveSafeErrorDomain = @"ArchiveViewer.ArchiveSafe";

namespace {
void setError(NSError **error, ASArchiveSafeErrorCode code, NSString *detail) {
    if (error) {
        *error = [NSError errorWithDomain:ASArchiveSafeErrorDomain code:code userInfo:@{
            NSLocalizedDescriptionKey: @"Archive output is unsafe or unavailable",
            @"detail": detail ?: @""
        }];
    }
}

ASArchiveSafeErrorCode posixCode(void) {
    if (errno == ENOSPC || errno == EDQUOT) return ASArchiveSafeErrorDiskFull;
    if (errno == ELOOP || errno == ENOTDIR) return ASArchiveSafeErrorUnsafePath;
    return ASArchiveSafeErrorWrite;
}

BOOL cancelled(ASArchiveCancellationCheck check, NSError **error) {
    if (check && check()) {
        setError(error, ASArchiveSafeErrorCancelled, @"");
        return YES;
    }
    return NO;
}
}

NSArray<NSString *> *ASValidatedComponents(NSString *path, NSError **error) {
    NSString *normalized = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    if (normalized.length == 0 || [normalized hasPrefix:@"/"] ||
        [normalized rangeOfString:@":"].location != NSNotFound ||
        [normalized rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        setError(error, ASArchiveSafeErrorUnsafePath, path);
        return nil;
    }
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *component in [normalized componentsSeparatedByString:@"/"]) {
        if (component.length == 0) continue;
        if ([component isEqualToString:@"."] || [component isEqualToString:@".."]) {
            setError(error, ASArchiveSafeErrorUnsafePath, path);
            return nil;
        }
        [result addObject:component];
    }
    if (result.count == 0) {
        setError(error, ASArchiveSafeErrorUnsafePath, path);
        return nil;
    }
    return result;
}

NSString *ASCanonicalPathKey(NSString *path) {
    return [[path precomposedStringWithCanonicalMapping]
            lowercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
}

int ASWalkDirectory(int parent, NSArray<NSString *> *parts, BOOL create, NSError **error) {
    if (parent < 0) {
        setError(error, ASArchiveSafeErrorWrite, @"");
        return -1;
    }
    int current = dup(parent);
    if (current < 0) {
        setError(error, posixCode(), @"");
        return -1;
    }
    for (NSString *part in parts) {
        const char *name = part.fileSystemRepresentation;
        if (create && mkdirat(current, name, 0755) < 0 && errno != EEXIST) {
            int saved = errno; close(current); errno = saved;
            setError(error, posixCode(), part);
            return -1;
        }
        int next = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0) {
            if (!create && errno == ENOENT) { close(current); return -1; }
            int saved = errno; close(current); errno = saved;
            setError(error, posixCode(), part);
            return -1;
        }
        close(current);
        current = next;
    }
    return current;
}

int ASOpenRootDirectory(NSURL *url, BOOL create, NSError **error) {
    if (!url.fileURL || ![url.path hasPrefix:@"/"]) {
        setError(error, ASArchiveSafeErrorUnsafePath, url.path);
        return -1;
    }
    int slash = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (slash < 0) {
        setError(error, posixCode(), @"/");
        return -1;
    }
    NSString *rootPath = url.path;
    for (NSString *alias in @[@"/var", @"/tmp", @"/etc"]) {
        if ([rootPath isEqualToString:alias] || [rootPath hasPrefix:[alias stringByAppendingString:@"/"]]) {
            char resolved[PATH_MAX];
            if (realpath(alias.fileSystemRepresentation, resolved)) {
                rootPath = [[NSString stringWithUTF8String:resolved]
                            stringByAppendingString:[rootPath substringFromIndex:alias.length]];
            }
            break;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in rootPath.pathComponents) if (![part isEqualToString:@"/"]) [parts addObject:part];
    int result = ASWalkDirectory(slash, parts, create, error);
    close(slash);
    return result;
}

BOOL ASOutputExists(int root, NSArray<NSString *> *parts, BOOL directory, BOOL *exists, NSError **error) {
    NSArray *parents = [parts subarrayWithRange:NSMakeRange(0, parts.count - 1)];
    int parent = ASWalkDirectory(root, parents, NO, error);
    if (parent < 0) {
        if (error && *error) return NO;
        if (exists) *exists = NO;
        return YES;
    }
    struct stat info = {};
    int result = fstatat(parent, parts.lastObject.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW);
    int saved = errno;
    close(parent);
    errno = saved;
    if (result < 0) {
        if (errno == ENOENT) { if (exists) *exists = NO; return YES; }
        setError(error, posixCode(), parts.lastObject);
        return NO;
    }
    if (S_ISLNK(info.st_mode) || (directory ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode))) {
        setError(error, ASArchiveSafeErrorUnsafePath, parts.lastObject);
        return NO;
    }
    if (exists) *exists = !directory;
    return YES;
}

NSString *ASCreateTemporaryDirectory(NSError **error) {
    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ArchiveViewer-XXXXXX"];
    NSMutableData *buffer = [[pattern dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [buffer appendBytes:"" length:1];
    char *bytes = static_cast<char *>(buffer.mutableBytes);
    if (!mkdtemp(bytes)) {
        setError(error, posixCode(), pattern);
        return nil;
    }
    return [NSString stringWithUTF8String:bytes];
}

BOOL ASPublishVerifiedFile(NSString *source, int root, NSArray<NSString *> *parts, NSInteger policy,
                           NSDate *modificationDate, ASArchiveCancellationCheck cancellationCheck,
                           NSError **error) {
    int parent = ASWalkDirectory(root, [parts subarrayWithRange:NSMakeRange(0, parts.count - 1)], YES, error);
    if (parent < 0) return NO;
    NSString *temporaryName = [@".ArchiveViewer-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int output = openat(parent, temporaryName.fileSystemRepresentation,
                        O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0600);
    if (output < 0) {
        setError(error, posixCode(), parts.lastObject); close(parent); return NO;
    }
    BOOL success = NO;
    int input = -1;
    do {
        input = open(source.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (input < 0) { setError(error, posixCode(), source); break; }
        std::vector<char> buffer(256 * 1024);
        ssize_t count = 0;
        while ((count = read(input, buffer.data(), buffer.size())) > 0) {
            if (cancelled(cancellationCheck, error)) break;
            ssize_t offset = 0;
            while (offset < count) {
                ssize_t written = write(output, buffer.data() + offset, (size_t)(count - offset));
                if (written < 0 && errno == EINTR) continue;
                if (written < 0) { setError(error, posixCode(), parts.lastObject); break; }
                offset += written;
            }
            if (error && *error) break;
        }
        if (count < 0) { setError(error, posixCode(), source); break; }
        if (error && *error) break;
        fchmod(output, 0644);
        if (modificationDate) {
            double value = modificationDate.timeIntervalSince1970;
            struct timespec times[2] = {
                {(time_t)value, (long)((value - floor(value)) * 1e9)},
                {(time_t)value, (long)((value - floor(value)) * 1e9)}
            };
            futimens(output, times);
        }
        if (cancelled(cancellationCheck, error)) break;
        const char *leaf = parts.lastObject.fileSystemRepresentation;
        struct stat target = {};
        if (fstatat(parent, leaf, &target, AT_SYMLINK_NOFOLLOW) == 0 && !S_ISREG(target.st_mode)) {
            setError(error, ASArchiveSafeErrorUnsafePath, parts.lastObject); break;
        }
        if (renameatx_np(parent, temporaryName.fileSystemRepresentation, parent, leaf,
                         policy == 1 ? 0 : RENAME_EXCL) < 0) {
            setError(error, errno == EEXIST ? ASArchiveSafeErrorConflict : posixCode(), parts.lastObject);
            break;
        }
        success = YES;
    } while (NO);
    if (input >= 0) close(input);
    close(output);
    if (!success) unlinkat(parent, temporaryName.fileSystemRepresentation, 0);
    close(parent);
    return success;
}
