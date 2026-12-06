#import "ZIPBridge.h"
#import "ArchiveSafeWriter.h"

#import <CoreFoundation/CFStringEncodingExt.h>

#include "mz.h"
#include "mz_crypt.h"
#include "mz_strm.h"
#include "mz_zip.h"
#include "mz_zip_rw.h"

#include <atomic>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

NSErrorDomain const ZPErrorDomain = @"ArchiveViewer.ZIP";

@implementation ZPCancellation { std::atomic_bool _cancelled; }
- (instancetype)init { if ((self = [super init])) _cancelled = false; return self; }
- (BOOL)isCancelled { return _cancelled.load(); }
- (void)cancel { _cancelled.store(true); }
@end
@implementation ZPEntry @end
@implementation ZPProgress @end
@implementation ZPResult @end

namespace {
std::mutex zipMutex;

struct Failure {
    NSInteger code;
    __strong NSString *detail;
    Failure(NSInteger value, NSString *text = @"") : code(value), detail(text ?: @"") {}
};

[[noreturn]] void fail(NSInteger code, NSString *detail = @"") { throw Failure(code, detail); }

void checkCancel(ZPCancellation *cancellation) {
    if (cancellation.cancelled) fail(11);
}

void safeCheck(BOOL success, NSError *error) {
    if (!success) fail(error ? error.code : 7, error.userInfo[@"detail"] ?: @"");
}

NSArray<NSString *> *safeComponents(NSString *path) {
    NSError *error = nil;
    NSArray<NSString *> *parts = ASValidatedComponents(path, &error);
    if (!parts) fail(error.code, error.userInfo[@"detail"] ?: path);
    return parts;
}

NSString *unicodePath(const mz_zip_file *info) {
    constexpr uint16_t unicodePathTag = 0x7075;
    constexpr size_t fieldHeaderSize = 4;
    constexpr size_t unicodeNameOffset = 5;
    const uint8_t *field = info->extrafield;
    size_t remaining = info->extrafield_size;
    if (!field || remaining < fieldHeaderSize) return nil;

    const uint32_t filenameCRC = mz_crypt_crc32_update(
        0, reinterpret_cast<const uint8_t *>(info->filename), info->filename_size);
    while (remaining >= fieldHeaderSize) {
        const uint16_t tag = field[0] | (field[1] << 8);
        const size_t length = field[2] | (field[3] << 8);
        field += fieldHeaderSize;
        remaining -= fieldHeaderSize;
        if (length > remaining) break;

        if (tag == unicodePathTag && length > unicodeNameOffset && field[0] == 1) {
            // The stored CRC covers the original filename bytes, excluding the terminator.
            const uint32_t storedCRC = uint32_t(field[1]) | (uint32_t(field[2]) << 8) |
                                       (uint32_t(field[3]) << 16) | (uint32_t(field[4]) << 24);
            const uint8_t *bytes = field + unicodeNameOffset;
            const size_t nameLength = length - unicodeNameOffset;
            if (storedCRC == filenameCRC && !std::memchr(bytes, 0, nameLength)) {
                NSString *name = [[NSString alloc] initWithBytes:bytes length:nameLength
                                                        encoding:NSUTF8StringEncoding];
                if (name.length > 0) return name;
            }
        }
        field += length;
        remaining -= length;
    }
    return nil;
}

NSString *entryName(const mz_zip_file *info) {
    if (!info || !info->filename) fail(2);
    const bool utf8 = (info->flag & MZ_ZIP_FLAG_UTF8) != 0;
    if (!utf8) {
        if (NSString *name = unicodePath(info)) return name;
    }
    NSString *name = [[NSString alloc] initWithBytes:info->filename length:info->filename_size
                                            encoding:NSUTF8StringEncoding];
    if (!name && !utf8) {
        const NSStringEncoding cp437 = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingDOSLatinUS);
        name = [[NSString alloc] initWithBytes:info->filename length:info->filename_size encoding:cp437];
    }
    if (!name) fail(2);
    return name;
}

void mapMinizip(int32_t code, NSString *path, BOOL passwordProvided) {
    if (code == MZ_OK) return;
    switch (code) {
        case MZ_PASSWORD_ERROR:
        case MZ_CRYPT_ERROR: fail(passwordProvided ? 4 : 3, path);
        case MZ_CRC_ERROR:
        case MZ_DATA_ERROR:
        case MZ_FORMAT_ERROR: fail(2, path);
        case MZ_MEM_ERROR: fail(15, path);
        case MZ_OPEN_ERROR: fail(5, path);
        case MZ_READ_ERROR:
        case MZ_SEEK_ERROR:
        case MZ_TELL_ERROR: fail(6, path);
        case MZ_WRITE_ERROR: fail(7, path);
        case MZ_EXIST_ERROR: fail(10, path);
        case MZ_SUPPORT_ERROR: fail(17, path);
        default: fail(17, [NSString stringWithFormat:@"minizip-ng %d: %@", code, path ?: @""]);
    }
}

struct Reader {
    void *value = nullptr;
    __strong NSString *aliasDirectory = nil;
    Reader() { value = mz_zip_reader_create(); if (!value) fail(15); }
    ~Reader() {
        if (value) { mz_zip_reader_close(value); mz_zip_reader_delete(&value); }
        if (aliasDirectory) [NSFileManager.defaultManager removeItemAtPath:aliasDirectory error:nil];
    }
};

struct FileDescriptor {
    int value = -1;
    explicit FileDescriptor(int fd = -1) : value(fd) {}
    ~FileDescriptor() { if (value >= 0) close(value); }
    FileDescriptor(const FileDescriptor &) = delete;
    FileDescriptor &operator=(const FileDescriptor &) = delete;
};

void openReader(Reader &reader, NSURL *url, NSString *password) {
    if (!url.fileURL) fail(1, url.path);
    if (password) mz_zip_reader_set_password(reader.value, password.UTF8String);
    int32_t result = mz_zip_reader_open_file(reader.value, url.fileSystemRepresentation);
    mapMinizip(result, url.lastPathComponent, password != nil);

    void *zipHandle = nullptr;
    uint32_t centralDisk = 0;
    if (mz_zip_reader_get_zip_handle(reader.value, &zipHandle) != MZ_OK ||
        mz_zip_get_disk_number_with_cd(zipHandle, &centralDisk) != MZ_OK || centralDisk == 0) return;

    NSString *base = [url.path stringByDeletingPathExtension];
    for (uint32_t disk = 1; disk <= centralDisk; disk++) {
        NSString *volume = [base stringByAppendingFormat:@".z%02u", disk];
        BOOL directory = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:volume isDirectory:&directory] || directory)
            fail(10, volume.lastPathComponent);
    }

    NSError *error = nil;
    reader.aliasDirectory = ASCreateTemporaryDirectory(&error);
    if (!reader.aliasDirectory) fail(error ? error.code : 7, error.userInfo[@"detail"]);
    NSString *aliasBase = [[reader.aliasDirectory stringByAppendingPathComponent:url.lastPathComponent]
                           stringByDeletingPathExtension];
    NSString *aliasArchive = [aliasBase stringByAppendingPathExtension:@"zip"];
    if (symlink(url.fileSystemRepresentation, aliasArchive.fileSystemRepresentation) < 0)
        fail(7, url.lastPathComponent);
    for (uint32_t disk = 1; disk <= centralDisk; disk++) {
        NSString *source = [base stringByAppendingFormat:@".z%02u", disk];
        NSString *alias = [aliasBase stringByAppendingFormat:@".z%02u", disk];
        if (symlink(source.fileSystemRepresentation, alias.fileSystemRepresentation) < 0)
            fail(7, source.lastPathComponent);
    }

    // Info-ZIP stores the tail of entry data in the final .zip volume. minizip-ng's
    // split stream expects that disk under the next .zNN name while reading data.
    NSString *finalDataAlias = [aliasBase stringByAppendingFormat:@".z%02u", centralDisk + 1];
    if (symlink(url.fileSystemRepresentation, finalDataAlias.fileSystemRepresentation) < 0)
        fail(7, url.lastPathComponent);
    result = mz_zip_reader_open_file(reader.value, aliasArchive.fileSystemRepresentation);
    mapMinizip(result, url.lastPathComponent, password != nil);
}

ZPEntry *makeEntry(const mz_zip_file *info, NSInteger index, BOOL split) {
    ZPEntry *entry = [ZPEntry new];
    entry.index = index;
    entry.path = entryName(info);
    entry.unpackedSize = info->uncompressed_size < 0 ? 0 : (uint64_t)info->uncompressed_size;
    entry.packedSize = info->compressed_size < 0 ? 0 : (uint64_t)info->compressed_size;
    entry.directory = mz_zip_attrib_is_dir(info->external_fa, info->version_madeby) == MZ_OK ||
                      [entry.path hasSuffix:@"/"];
    entry.redirected = (info->linkname != nullptr && info->linkname[0] != 0) ||
                       mz_zip_attrib_is_symlink(info->external_fa, info->version_madeby) == MZ_OK;
    entry.encrypted = (info->flag & MZ_ZIP_FLAG_ENCRYPTED) != 0;
    entry.split = split || info->disk_number > 0;
    if (info->modified_date > 0) entry.modificationDate = [NSDate dateWithTimeIntervalSince1970:info->modified_date];
    return entry;
}

NSArray<ZPEntry *> *listEntries(NSURL *url, NSString *password, ZPCancellation *cancellation) {
    Reader reader;
    openReader(reader, url, password);
    void *zipHandle = nullptr;
    uint32_t centralDisk = 0;
    if (mz_zip_reader_get_zip_handle(reader.value, &zipHandle) == MZ_OK)
        mz_zip_get_disk_number_with_cd(zipHandle, &centralDisk);
    if (centralDisk > 0) {
        NSString *base = [url.path stringByDeletingPathExtension];
        for (uint32_t disk = 1; disk <= centralDisk; disk++) {
            NSString *volume = [base stringByAppendingFormat:@".z%02u", disk];
            BOOL directory = NO;
            if (![NSFileManager.defaultManager fileExistsAtPath:volume isDirectory:&directory] || directory)
                fail(10, volume.lastPathComponent);
        }
    }
    NSMutableArray<ZPEntry *> *entries = [NSMutableArray array];
    int32_t code = mz_zip_reader_goto_first_entry(reader.value);
    if (code == MZ_END_OF_LIST) return entries;
    mapMinizip(code, url.lastPathComponent, password != nil);
    while (code == MZ_OK) {
        checkCancel(cancellation);
        mz_zip_file *info = nullptr;
        mapMinizip(mz_zip_reader_entry_get_info(reader.value, &info), @"", password != nil);
        [entries addObject:makeEntry(info, entries.count, centralDisk > 0)];
        code = mz_zip_reader_goto_next_entry(reader.value);
    }
    if (code != MZ_END_OF_LIST) mapMinizip(code, url.lastPathComponent, password != nil);
    return entries;
}

NSArray<NSString *> *outputComponents(ZPEntry *entry, NSDictionary<NSNumber *, NSString *> *paths) {
    safeComponents(entry.path);
    if (paths && !paths[@(entry.index)]) fail(1, entry.path);
    return safeComponents(paths ? paths[@(entry.index)] : entry.path);
}

void validatePlan(NSArray<ZPEntry *> *entries, NSIndexSet *indexes,
                  NSDictionary<NSNumber *, NSString *> *paths) {
    NSMutableDictionary<NSString *, NSString *> *spellings = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *files = [NSMutableSet set];
    NSMutableSet<NSString *> *leaves = [NSMutableSet set];
    for (ZPEntry *entry in entries) {
        if (indexes && ![indexes containsIndex:entry.index]) continue;
        NSArray<NSString *> *parts = outputComponents(entry, paths);
        if (entry.redirected) fail(14, entry.path);
        NSString *prefix = @"";
        for (NSUInteger index = 0; index < parts.count; index++) {
            prefix = prefix.length ? [prefix stringByAppendingFormat:@"/%@", parts[index]] : parts[index];
            NSString *key = ASCanonicalPathKey(prefix);
            if (spellings[key] && ![spellings[key] isEqualToString:prefix]) fail(18, prefix);
            spellings[key] = prefix;
            if ([files containsObject:key]) fail(18, prefix);
            if (index == parts.count - 1) {
                if ([leaves containsObject:key]) fail(18, prefix);
                [leaves addObject:key];
                if (!entry.directory) {
                    for (NSString *other in spellings)
                        if ([other hasPrefix:[key stringByAppendingString:@"/"]]) fail(18, prefix);
                    [files addObject:key];
                }
            }
        }
    }
}

void setError(NSError **error, Failure failure, NSInteger completed = 0) {
    if (error) *error = [NSError errorWithDomain:ZPErrorDomain code:failure.code userInfo:@{
        NSLocalizedDescriptionKey: @"ZIP operation failed",
        @"detail": failure.detail ?: @"",
        @"required": @0,
        @"completed": @(completed)
    }];
}
}

@implementation ZIPBridge
+ (NSString *)version { return [NSString stringWithUTF8String:MZ_VERSION]; }

+ (NSArray<ZPEntry *> *)listURL:(NSURL *)url password:(NSString *)password
                   cancellation:(ZPCancellation *)cancellation error:(NSError **)error {
    std::lock_guard<std::mutex> lock(zipMutex);
    try { return listEntries(url, password, cancellation); }
    catch (Failure failure) { setError(error, failure); }
    catch (std::bad_alloc &) { setError(error, Failure(15)); }
    catch (...) { setError(error, Failure(17)); }
    return nil;
}

+ (ZPResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(NSIndexSet *)indexes
              outputPaths:(NSDictionary<NSNumber *,NSString *> *)outputPaths password:(NSString *)password
                 overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit
              cancellation:(ZPCancellation *)cancellation progress:(ZPProgressHandler)progress
                     error:(NSError **)error {
    (void)dictionaryLimit;
    std::lock_guard<std::mutex> lock(zipMutex);
    NSInteger completed = 0;
    NSString *stageDirectory = nil;
    try {
        NSArray<ZPEntry *> *entries = listEntries(url, password, cancellation);
        validatePlan(entries, indexes, outputPaths);
        if (indexes && indexes.lastIndex != NSNotFound && indexes.lastIndex >= entries.count) fail(1);
        uint64_t total = 0;
        for (ZPEntry *entry in entries) if ((!indexes || [indexes containsIndex:entry.index]) && !entry.directory) {
            if (UINT64_MAX - total < entry.unpackedSize) fail(1);
            total += entry.unpackedSize;
        }
        NSError *safeError = nil;
        FileDescriptor existingRoot(ASOpenRootDirectory(destination, NO, &safeError));
        if (existingRoot.value < 0 && safeError) fail(safeError.code, safeError.userInfo[@"detail"]);
        if (existingRoot.value >= 0) {
            struct stat sourceInfo = {};
            if (stat(url.fileSystemRepresentation, &sourceInfo) < 0) fail(5, url.path);
            for (ZPEntry *entry in entries) if (!indexes || [indexes containsIndex:entry.index]) {
                NSArray *parts = outputComponents(entry, outputPaths);
                BOOL exists = NO;
                safeError = nil;
                BOOL checked = ASOutputExists(existingRoot.value, parts, entry.directory, &exists, &safeError);
                safeCheck(checked, safeError);
                if (exists && overwrite == 0) fail(13, entry.path);
                int parent = ASWalkDirectory(existingRoot.value,
                    [parts subarrayWithRange:NSMakeRange(0, parts.count - 1)], NO, &safeError);
                if (parent >= 0) {
                    struct stat targetInfo = {};
                    NSString *leaf = (NSString *)parts.lastObject;
                    if (fstatat(parent, leaf.fileSystemRepresentation, &targetInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
                        sourceInfo.st_dev == targetInfo.st_dev && sourceInfo.st_ino == targetInfo.st_ino) {
                        close(parent); fail(12, entry.path);
                    }
                    close(parent);
                } else if (safeError) fail(safeError.code, safeError.userInfo[@"detail"]);
            }
        }
        safeError = nil;
        FileDescriptor root(ASOpenRootDirectory(destination, YES, &safeError));
        if (root.value < 0) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);
        stageDirectory = ASCreateTemporaryDirectory(&safeError);
        if (!stageDirectory) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);

        Reader reader;
        openReader(reader, url, password);
        ZPResult *result = [ZPResult new];
        uint64_t processed = 0;
        int32_t code = mz_zip_reader_goto_first_entry(reader.value);
        if (code == MZ_END_OF_LIST) {
            [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
            return result;
        }
        mapMinizip(code, url.lastPathComponent, password != nil);
        NSInteger index = 0;
        while (code == MZ_OK) {
            checkCancel(cancellation);
            mz_zip_file *info = nullptr;
            mapMinizip(mz_zip_reader_entry_get_info(reader.value, &info), @"", password != nil);
            ZPEntry *current = makeEntry(info, index, NO);
            ZPEntry *expected = entries[index];
            if (![current.path isEqualToString:expected.path] || current.unpackedSize != expected.unpackedSize ||
                current.redirected != expected.redirected) fail(2, current.path);
            BOOL selected = !indexes || [indexes containsIndex:index];
            if (selected) {
                NSArray *parts = outputComponents(current, outputPaths);
                BOOL exists = NO;
                safeError = nil;
                BOOL checked = ASOutputExists(root.value, parts, current.directory, &exists, &safeError);
                safeCheck(checked, safeError);
                if (overwrite == 2 && exists) {
                    result.skippedFiles++;
                    if (!current.directory) total -= current.unpackedSize;
                } else if (current.directory) {
                    int directory = ASWalkDirectory(root.value, parts, YES, &safeError);
                    if (directory < 0) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);
                    close(directory);
                } else {
                    if (current.encrypted && password == nil) fail(3, current.path);
                    ZPProgress *update = [ZPProgress new];
                    update.path = current.path; update.phase = @"extract";
                    update.processedBytes = processed; update.totalBytes = total; update.completedFiles = completed;
                    if (progress) progress(update);
                    NSString *temporary = [stageDirectory stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
                    FileDescriptor output(open(temporary.fileSystemRepresentation,
                                               O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0600));
                    if (output.value < 0) fail(errno == ENOSPC ? 8 : 7, current.path);
                    int32_t openCode = mz_zip_reader_entry_open(reader.value);
                    mapMinizip(openCode, current.path, password != nil);
                    uint64_t decoded = 0;
                    std::vector<uint8_t> buffer(256 * 1024);
                    while (true) {
                        checkCancel(cancellation);
                        int32_t count = mz_zip_reader_entry_read(reader.value, buffer.data(), (int32_t)buffer.size());
                        if (count < 0) { mz_zip_reader_entry_close(reader.value); mapMinizip(count, current.path, password != nil); }
                        if (count == 0) break;
                        int32_t offset = 0;
                        while (offset < count) {
                            ssize_t written = write(output.value, buffer.data() + offset, (size_t)(count - offset));
                            if (written < 0 && errno == EINTR) continue;
                            if (written < 0) { mz_zip_reader_entry_close(reader.value); fail(errno == ENOSPC ? 8 : 7, current.path); }
                            offset += (int32_t)written;
                        }
                        decoded += (uint64_t)count;
                        processed += (uint64_t)count;
                        update.processedBytes = processed;
                        if (progress) progress(update);
                    }
                    mapMinizip(mz_zip_reader_entry_close(reader.value), current.path, password != nil);
                    if (decoded != current.unpackedSize) fail(2, current.path);
                    fsync(output.value);
                    update.phase = @"publish";
                    if (progress) progress(update);
                    safeError = nil;
                    BOOL published = ASPublishVerifiedFile(temporary, root.value, parts, overwrite,
                        current.modificationDate, ^BOOL{ return cancellation.cancelled; }, &safeError);
                    safeCheck(published, safeError);
                    [NSFileManager.defaultManager removeItemAtPath:temporary error:nil];
                    completed++;
                    result.completedFiles = completed;
                    update.completedFiles = completed;
                    if (progress) progress(update);
                }
            }
            index++;
            code = mz_zip_reader_goto_next_entry(reader.value);
        }
        if (code != MZ_END_OF_LIST) mapMinizip(code, url.lastPathComponent, password != nil);
        [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        return result;
    } catch (Failure failure) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, failure, completed);
    } catch (std::bad_alloc &) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, Failure(15), completed);
    } catch (...) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, Failure(17), completed);
    }
    return nil;
}
@end
