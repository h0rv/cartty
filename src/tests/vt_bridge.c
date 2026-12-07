/* Keep Ghostty's enums, tagged unions and opaque handles on the C side. */
#include <ghostty/vt.h>
#include <string.h>

_Static_assert(GHOSTTY_VT_VERSION_MAJOR == 1 && GHOSTTY_VT_VERSION_MINOR == 0 &&
               GHOSTTY_VT_VERSION_PATCH == 2, "expected libghostty-vt 1.0.2");

GhosttyTerminal vt_new(uint16_t cols, uint16_t rows) {
    GhosttyTerminal t = NULL;
    if (ghostty_terminal_new(NULL, &t, cols, rows) != GHOSTTY_SUCCESS) return NULL;
    if (ghostty_terminal_resize(t, cols, rows, 1, 2) != GHOSTTY_SUCCESS) {
        ghostty_terminal_free(t);
        return NULL;
    }
    return t;
}

static void count_reply(GhosttyTerminal term, void *context, const uint8_t *bytes, size_t len) {
    (void)term;
    (void)bytes;
    *(size_t *)context += len;
}

bool vt_count_replies(GhosttyTerminal t, size_t *count) {
    return ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_USERDATA, count) == GHOSTTY_SUCCESS &&
           ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void *)count_reply) == GHOSTTY_SUCCESS;
}

int vt_alt(GhosttyTerminal t) {
    GhosttyTerminalScreen screen;
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) != GHOSTTY_SUCCESS) return -1;
    return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE;
}

int vt_flags(GhosttyTerminal t) {
    GhosttyKittyKeyFlags flags;
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &flags) != GHOSTTY_SUCCESS) return -1;
    return flags;
}

int vt_mode(GhosttyTerminal t, uint16_t mode) {
    GhosttyTerminalModeConfig m = { .mode = ghostty_mode_new(mode, false) };
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_MODE, &m) != GHOSTTY_SUCCESS) return -1;
    return m.value;
}

/* Return the codepoint, plus RGB foreground and background (or -1 if unset). */
static int rgb(GhosttyStyleColor color) {
    if (color.tag != GHOSTTY_STYLE_COLOR_RGB) return -1;
    GhosttyColorRgb c = color.value.rgb;
    return c.r << 16 | c.g << 8 | c.b;
}

int vt_cell(GhosttyTerminal t, uint16_t x, uint16_t y, int *fg, int *bg) {
    GhosttyGridRef ref = {0};
    GhosttyPoint p = { .tag = GHOSTTY_POINT_TAG_ACTIVE, .value.coordinate = { .x = x, .y = y } };
    GhosttyCell cell;
    uint32_t cp;
    GhosttyStyle style;
    if (ghostty_terminal_grid_ref(t, p, &ref) != GHOSTTY_SUCCESS ||
        ghostty_grid_ref_cell(&ref, &cell) != GHOSTTY_SUCCESS ||
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CODEPOINT, &cp) != GHOSTTY_SUCCESS ||
        ghostty_grid_ref_style(&ref, &style) != GHOSTTY_SUCCESS) return -1;
    *fg = rgb(style.fg_color);
    *bg = rgb(style.bg_color);
    return (int)cp;
}

/* 0 = absent, 1 = present and exact RGB payload, -1 = error/mismatch. */
int vt_image(GhosttyTerminal t, uint32_t id, const uint8_t *rgb24, size_t len) {
    GhosttyKittyGraphics g;
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &g) != GHOSTTY_SUCCESS || !g) return -1;
    GhosttyKittyGraphicsImage img = ghostty_kitty_graphics_image(g, id);
    if (!img) return 0;
    GhosttyString data;
    if (ghostty_kitty_graphics_image_get(img, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &data) != GHOSTTY_SUCCESS ||
        data.len != len || memcmp(data.ptr, rgb24, len) != 0) return -1;
    return 1;
}

/* Check the emulator's actual draw rectangle, not just the APC header. */
bool vt_placement(GhosttyTerminal t, uint32_t id, uint32_t width, uint32_t height, int col, int row) {
    GhosttyKittyGraphics g;
    if (ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &g) != GHOSTTY_SUCCESS || !g) return false;
    GhosttyKittyGraphicsImage img = ghostty_kitty_graphics_image(g, id);
    GhosttyKittyGraphicsPlacementIterator it;
    if (!img || ghostty_kitty_graphics_placement_iterator_new(NULL, &it) != GHOSTTY_SUCCESS) return false;
    GhosttyKittyGraphicsPlacementRenderInfo info = GHOSTTY_INIT_SIZED(GhosttyKittyGraphicsPlacementRenderInfo);
    bool ok = ghostty_kitty_graphics_get(g, GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, &it) == GHOSTTY_SUCCESS &&
              ghostty_kitty_graphics_placement_next(it) &&
              ghostty_kitty_graphics_placement_render_info(it, img, t, &info) == GHOSTTY_SUCCESS &&
              info.viewport_visible && info.viewport_col == col && info.viewport_row == row &&
              info.pixel_width == width && info.pixel_height == height && !ghostty_kitty_graphics_placement_next(it);
    ghostty_kitty_graphics_placement_iterator_free(it);
    return ok;
}

size_t vt_key(GhosttyTerminal t, bool z, bool release, uint8_t *bytes, size_t cap) {
    GhosttyKeyEncoder encoder;
    if (ghostty_key_encoder_new(NULL, &encoder) != GHOSTTY_SUCCESS) return 0;
    size_t written = 0;
    GhosttyKeyEvent event;
    if (ghostty_key_event_new(NULL, &event) == GHOSTTY_SUCCESS) {
        if (ghostty_key_encoder_set_from_terminal(encoder, t) == GHOSTTY_SUCCESS &&
            ghostty_key_event_set_key(event, z ? GHOSTTY_KEY_Z : GHOSTTY_KEY_ARROW_RIGHT) == GHOSTTY_SUCCESS &&
            ghostty_key_event_set_action(event, release ? GHOSTTY_KEY_ACTION_RELEASE : GHOSTTY_KEY_ACTION_PRESS) == GHOSTTY_SUCCESS &&
            (!z || ghostty_key_event_set_unshifted_codepoint(event, 'z') == GHOSTTY_SUCCESS) &&
            (!z || ghostty_key_event_set_utf8(event, (GhosttyString){ .ptr = (const uint8_t *)"z", .len = 1 }) == GHOSTTY_SUCCESS)) {
            if (ghostty_key_encoder_encode(encoder, event, bytes, cap, &written) != GHOSTTY_SUCCESS) written = 0;
        }
        ghostty_key_event_free(event);
    }
    ghostty_key_encoder_free(encoder);
    return written;
}
