#import <Foundation/Foundation.h>
#include <leveldb/db.h>
#include <memory>
static std::string Enc(NSString *text, bool latin = true) {
    NSData *data = [text dataUsingEncoding:latin ? NSISOLatin1StringEncoding : NSUTF16LittleEndianStringEncoding];
    std::string bytes(1, latin ? '\1' : '\0'); bytes.append(static_cast<const char *>(data.bytes), data.length); return bytes;
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 64;
        leveldb::Options options; options.create_if_missing = true; options.compression = leveldb::kSnappyCompression;
        leveldb::DB *raw = nullptr; if (!leveldb::DB::Open(options, argv[1], &raw).ok()) return 65;
        std::unique_ptr<leveldb::DB> db(raw); leveldb::WriteOptions w; w.sync = true;
        std::string prefix("_https://platform.openai.com"); prefix.push_back('\0');
        db->Put(w, prefix + Enc(@"session"), Enc(@"sess-obsolete-must-not-import"));
        db->Put(w, prefix + Enc(@"deleted"), Enc(@"deleted-must-not-import"));
        db->Put(w, prefix + Enc(@"latin"), Enc(@"caf\u00e9"));
        db->Put(w, prefix + Enc(@"unicode", false), Enc(@"中文 😀", false));
        db->Put(w, prefix + Enc(@"compressed"), Enc([@"fixture-" stringByPaddingToLength:40000 withString:@"fixture-" startingAtIndex:0]));
        std::string other("_https://unrelated.example"); other.push_back('\0');
        db->Put(w, other + Enc(@"private"), Enc(@"unrelated-must-not-import"));
        db->CompactRange(nullptr, nullptr);
        db->Put(w, prefix + Enc(@"session"), Enc(@"sess-current-fixture"));
        db->Delete(w, prefix + Enc(@"deleted"));
        return 0;
    }
}
