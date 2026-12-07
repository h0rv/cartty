#include "cartridge.h"
#include "cart.h"
#include <png.h>
#include <zlib.h>
#include <stdlib.h>
#include <string.h>

/* tic80_load returns void and its chunk reader assumes trusted lengths. Check
   the byte stream first, including the stream embedded in PNG cartridges. */
static int valid_raw(const unsigned char *p, size_t n) {
    size_t bank_sizes[TIC_BANKS] = {0};
    int code = 0;
    if (!p || n > TIC_CART_SAVE_SIZE) return 0;
    while (n >= 4) {
        unsigned type = p[0] & 31, bank = p[0] >> 5;
        size_t size = p[1] | ((unsigned)p[2] << 8);
        p += 4; n -= 4;
        if (!size && (type == 5 || type == 19)) size = TIC_BANK_SIZE;
        if (size > n || (!size && type != 17) || (type == 19 && bank >= TIC_BINARY_BANKS)) return 0;
        if (type == 5) { code = 1; bank_sizes[bank] = size; }
        if (type == 16) {
            /* The deprecated loader inflates directly into a fixed C string. */
            Bytef *tmp = malloc(TIC_CODE_SIZE);
            uLongf written = TIC_CODE_SIZE - 1;
            int ok = tmp && uncompress(tmp, &written, p, size) == Z_OK && written && tmp[0];
            free(tmp);
            if (!ok) return 0;
            code = 1;
        }
        p += size; n -= size;
    }
    size_t total = 0;
    for (unsigned i = 0; i < TIC_BANKS; ++i) total += bank_sizes[i];
    return !n && code && total < TIC_CODE_SIZE;
}

static unsigned be32(const unsigned char *p) {
    return ((unsigned)p[0] << 24) | ((unsigned)p[1] << 16) | ((unsigned)p[2] << 8) | p[3];
}

/* Older PNGs store the compressed bytes in the low bits of RGBA channels. */
static unsigned char *pixel_payload(const unsigned char *p, size_t n, size_t *out_n) {
    png_image image = {.version = PNG_IMAGE_VERSION};
    unsigned char *pixels = NULL, *zip = NULL;
    if (!png_image_begin_read_from_memory(&image, p, n)) goto done;
    image.format = PNG_FORMAT_RGBA;
    if ((uint64_t)image.width * image.height > 4096u * 4096u) goto done;
    size_t count = PNG_IMAGE_SIZE(image);
    if (count < 8 || !(pixels = malloc(count)) || !png_image_finish_read(&image, NULL, pixels, 0, NULL)) goto done;
    unsigned header = 0;
    for (unsigned i = 0; i < 8; ++i) header |= (unsigned)(pixels[i] & 15) << (4 * i);
    unsigned bits = header & 255, size = header >> 8;
    if (!bits || bits > 8 || !size || size > TIC_CART_ZIP_SIZE || (size_t)size * 8 > (count - 8) * bits) goto done;
    zip = calloc(size, 1);
    if (!zip) goto done;
    for (size_t bit = 0; bit < size * 8u; ++bit)
        zip[bit / 8] |= ((pixels[8 + bit / bits] >> (bit % bits)) & 1) << (bit % 8);
    *out_n = size;
done:
    png_image_free(&image);
    free(pixels);
    return zip;
}
int cartty_tic_unpack(const unsigned char **bytes, size_t *length, unsigned char **allocation) {
    const unsigned char *p = *bytes;
    size_t n = *length;
    if (!p || n < 8 || memcmp(p, "\x89PNG\r\n\x1a\n", 8)) return valid_raw(p, n);
    const unsigned char *zip = NULL;
    unsigned char *pixels_zip = NULL;
    size_t zip_n = 0, pos = 8;
    while (n - pos >= 12) {
        unsigned len = be32(p + pos);
        const unsigned char *tag = p + pos + 4;
        if (len > n - pos - 12) return 0;
        if (!memcmp(tag, "caRt", 4)) {
            if (len > TIC_CART_ZIP_SIZE || crc32(0, tag, len + 4) != be32(tag + 4 + len)) return 0;
            zip = tag + 4; zip_n = len;
            break;
        }
        pos += 12 + (size_t)len;
    }
    if (!zip) zip = pixels_zip = pixel_payload(p, n, &zip_n);
    int ok = 0;
    if (zip) {
        uLongf size = TIC_CART_SAVE_SIZE;
        *allocation = malloc(size);
        if (*allocation && uncompress(*allocation, &size, zip, zip_n) == Z_OK && valid_raw(*allocation, size)) {
            *bytes = *allocation; *length = size; ok = 1;
        }
    }
    free(pixels_zip);
    return ok;
}
