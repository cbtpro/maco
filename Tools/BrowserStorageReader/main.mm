#import <Foundation/Foundation.h>
#include <leveldb/db.h>
#include <leveldb/cache.h>
#include <leveldb/env.h>
#include "helpers/memenv/memenv.h"
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <memory>
#include <sys/resource.h>

static NSString *Decode(const leveldb::Slice &bytes) {
    if (bytes.size() < 1) return nil;
    const uint8_t format = static_cast<uint8_t>(bytes[0]);
    if (format != 0 && format != 1) return nil;
    if (format == 0 && (bytes.size() - 1) % 2 != 0) return nil;
    return [[NSString alloc] initWithBytes:bytes.data() + 1 length:bytes.size() - 1
                                encoding:format == 0 ? NSUTF16LittleEndianStringEncoding : NSISOLatin1StringEncoding];
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 64;
        struct rlimit cpu = {5, 6}; setrlimit(RLIMIT_CPU, &cpu);
        struct rlimit output = {32 * 1024 * 1024, 32 * 1024 * 1024}; setrlimit(RLIMIT_FSIZE, &output);
        // Recovery, log replay, and all library writes happen in memory, never in the browser profile or temporary files.
        std::unique_ptr<leveldb::Env> memory(leveldb::NewMemEnv(leveldb::Env::Default()));
        const std::string virtualPath = "/maco-openai-import";
        memory->CreateDir(virtualPath);
        NSString *source = [NSString stringWithUTF8String:argv[1]];
        NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:source error:nil];
        if (!names) return 65;
        NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^(CURRENT|MANIFEST-[0-9]+|[0-9]+\\.(ldb|sst|log))$" options:0 error:nil];
        size_t copied = 0, streamed = 0, files = 0;
        for (NSString *name in names) {
            if ([pattern numberOfMatchesInString:name options:0 range:NSMakeRange(0, name.length)] != 1) continue;
            if (++files > 4096) return 67;
            int fd = open([[source stringByAppendingPathComponent:name] fileSystemRepresentation], O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            if (fd < 0) return 65;
            struct stat info; if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size < 0 || info.st_size > 64 * 1024 * 1024) { close(fd); return 67; }
            copied += info.st_size; if (copied > 128 * 1024 * 1024) { close(fd); return 67; }
            leveldb::WritableFile *rawFile = nullptr;
            if (!memory->NewWritableFile(virtualPath + "/" + name.UTF8String, &rawFile).ok()) { close(fd); return 65; }
            std::unique_ptr<leveldb::WritableFile> file(rawFile);
            char buffer[65536]; ssize_t n;
            while ((n = read(fd, buffer, sizeof(buffer))) > 0) {
                streamed += n; if (streamed > 128 * 1024 * 1024) { close(fd); return 67; }
                if (!file->Append(leveldb::Slice(buffer, n)).ok()) { close(fd); return 65; }
            }
            close(fd); if (n < 0 || !file->Close().ok()) return 65;
        }
        std::string current;
        if (!leveldb::ReadFileToString(memory.get(), virtualPath + "/CURRENT", &current).ok() || current.size() > 128) return 65;
        NSString *manifest = [[NSString alloc] initWithBytes:current.data() length:current.size() encoding:NSASCIIStringEncoding];
        if (!manifest || [manifest rangeOfString:@"^MANIFEST-[0-9]+\\n$" options:NSRegularExpressionSearch].location == NSNotFound) return 65;
        leveldb::Options options;
        options.env = memory.get();
        options.create_if_missing = false; options.paranoid_checks = true; options.reuse_logs = true;
        options.max_open_files = 16; options.write_buffer_size = 1024 * 1024;
        std::unique_ptr<leveldb::Cache> cache(leveldb::NewLRUCache(1024 * 1024)); options.block_cache = cache.get();
        leveldb::DB *raw = nullptr;
        auto status = leveldb::DB::Open(options, virtualPath, &raw);
        if (!status.ok()) return 65; // Never print database messages or credential-bearing records.
        std::unique_ptr<leveldb::DB> db(raw);
        leveldb::ReadOptions read; read.verify_checksums = true; read.fill_cache = false;
        std::unique_ptr<leveldb::Iterator> iterator(db->NewIterator(read));
        std::string prefix("_https://platform.openai.com"); prefix.push_back('\0');
        NSMutableDictionary<NSString *, NSString *> *entries = [NSMutableDictionary dictionary];
        size_t length = 0;
        for (iterator->Seek(prefix); iterator->Valid() && iterator->key().starts_with(prefix); iterator->Next()) {
            const auto keyBytes = iterator->key();
            const auto valueBytes = iterator->value();
            if (keyBytes.size() > 64 * 1024 || valueBytes.size() > 2 * 1024 * 1024) return 67;
            NSString *key = Decode(leveldb::Slice(keyBytes.data() + prefix.size(), keyBytes.size() - prefix.size()));
            NSString *value = Decode(valueBytes);
            if (!key || !value || entries[key] != nil) return 65;
            length += [key lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            if (entries.count >= 512 || length > 2 * 1024 * 1024) return 67;
            entries[key] = value;
        }
        if (!iterator->status().ok()) return 65;
        if (entries.count == 0) return 66;
        NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"origin": @"https://platform.openai.com", @"entries": entries} options:0 error:nil];
        if (!json || json.length > 2 * 1024 * 1024) return 67;
        [[NSFileHandle fileHandleWithStandardOutput] writeData:json];
        return 0;
    }
}
