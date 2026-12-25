-- Unpacks gzip answers. Compressed pages are several times smaller, which
-- matters on the Kindle's slow Wi-Fi. Returns nil when zlib cannot be used.

local ok, unpack_gzip = pcall(function()
    local ffi = require("ffi")
    local z = ffi.loadlib and ffi.loadlib("z", 1) or ffi.load("z")
    ffi.cdef[[
    typedef struct {
        const uint8_t *next_in; unsigned avail_in; unsigned long total_in;
        uint8_t *next_out; unsigned avail_out; unsigned long total_out;
        const char *msg; void *state;
        void *zalloc; void *zfree; void *opaque;
        int data_type; unsigned long adler; unsigned long reserved;
    } folio_z_stream;
    int inflateInit2_(folio_z_stream *, int, const char *, int);
    int inflate(folio_z_stream *, int);
    int inflateEnd(folio_z_stream *);
    ]]
    local SIZE = 65536
    local function run(data, limit)
        local stream = ffi.new("folio_z_stream")
        if z.inflateInit2_(stream, 47, "1", ffi.sizeof(stream)) ~= 0 then return end
        local buffer, out, total, code = ffi.new("uint8_t[?]", SIZE), {}, 0, 0
        stream.next_in, stream.avail_in = ffi.cast("const uint8_t *", data), #data
        repeat
            stream.next_out, stream.avail_out = buffer, SIZE
            code = z.inflate(stream, 0)
            local got = SIZE - stream.avail_out
            out[#out + 1] = ffi.string(buffer, got)
            total = total + got
        until code ~= 0 or got == 0 or total >= limit
        z.inflateEnd(stream)
        if code == 0 or code == 1 then return table.concat(out) end
    end
    -- Only trust it after it has unpacked something known.
    local sample = "\031\139\008\000\000\000\000\000\002\255\075\203\207\201\204\007\000\198\012\234\155\005\000\000\000"
    assert(run(sample, 1000) == "folio")
    return run
end)

return ok and unpack_gzip or nil
