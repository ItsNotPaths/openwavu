// Stock TK6 customize presenter (customize_render.wasm): the menu rows on the left, the dressed fighter on the right,
// turned by the right stick. It wears the view's loadout as a match would (t6_wear), so what shows is what plays. On done
// it saves the loadout as the outfit the app named.
// (hole tk6-customize-pose :tags (tk6 look) :sev polish) the fighter stands in the glb rest pose, not the idle.
#include <SDL3/SDL.h>
#include <math.h>
#include <stddef.h>
#include <string.h>

#include "customize/shop.h"
#include "customize/view.h"
#include "gameplay/wear.h"
#include "gamerender/outfit.h"
#include "openwavu.h"
#include "ow_db.h"
#include "sqlite3.h"

static const char DB_PATH[] = "tk6.db";
static const float TEXT_SCALE = 2;
static const float LINE = 12;           // debug text line height, before the scale
static const float VALUE_COLUMN = 150;  // before the scale
static const float TURN_SPEED = 3;     // radians a second, stick fully over
static const float STICK_DEAD = 0.2f;  // lean under this does not turn
static const float STICK_FULL = 32767;
static const float FULL_TURN = 6.2831853f;

static sqlite3 *db;
static T6Shop shop;
static T6CustomizeView view;
static T6Loadout dressed;  // the loadout the outfit was last loaded for
static T6Outfit outfit;
static float turn, lean;  // lean: the right stick, -1..1
static char target[T6_OUTFIT_NAME_BYTES];  // the outfit save; empty: none
static bool saved;

static struct {
    OwScene scene;
    OwLight light;
    OwNode nodes[T6_OUTFIT_PARTS_MAX + T6_OUTFIT_HIDDEN_MAX];
} block;

static bool read_view(void) {
    return ow_view(&view, sizeof view) == (int32_t)sizeof view && view.version == T6_CUSTOMIZE_VIEW_VERSION;
}

static void dress(void) {
    if (memcmp(&dressed, &view.loadout, sizeof dressed) == 0) return;
    dressed = view.loadout;
    T6Worn worn;
    if (t6_wear(db, &dressed, &worn)) return;
    t6_outfit_load(db, 0, &dressed, worn.slots, &outfit);
}

static void read_stick(void) {
    SDL_Event event;
    while (SDL_PollEvent(&event)) {
        if (event.type == SDL_EVENT_GAMEPAD_AXIS_MOTION && event.gaxis.axis == SDL_GAMEPAD_AXIS_RIGHTX) lean = event.gaxis.value / STICK_FULL;
    }
}

static void send_scene(float seconds) {
    if (fabsf(lean) > STICK_DEAD) turn = fmodf(turn + seconds * TURN_SPEED * lean, FULL_TURN);
    OwScene *scene = &block.scene;
    OW_SCENE_SIZES(scene);
    scene->camera = (OwCamera){.position = {-0.8f, 1.1f, 3.4f}, .target = {-0.8f, 0.95f, 0}, .fov = 0.7f};
    scene->ambient = (OwColor){0.5f, 0.5f, 0.55f, 1};
    block.light = (OwLight){.kind = OW_LIGHT_DIRECTIONAL, .color = {1, 0.97f, 0.9f, 0.8f}, .direction = {0.3f, -1, -0.6f}};
    scene->light_count = 1;
    scene->light_offset = offsetof(typeof(block), light);
    OwNode template = {
        .transform = {.rotation = {0, sinf(turn / 2), 0, cosf(turn / 2)}, .scale = {1, 1, 1}},
        .class = OW_CLASS_GAMEPLAY,
    };
    scene->node_count = t6_outfit_nodes(&outfit, template, block.nodes, sizeof block.nodes / sizeof block.nodes[0]);
    scene->node_offset = offsetof(typeof(block), nodes);
    ow_scene_submit(scene, sizeof block);
}

static void text_at(float x, float y, const char *text) { SDL_RenderDebugText(ow_renderer(), x, y, text); }

static void draw_rows(void) {
    SDL_Renderer *renderer = ow_renderer();
    SDL_SetRenderScale(renderer, TEXT_SCALE, TEXT_SCALE);
    float x = 8, y = 8;
    SDL_SetRenderDrawColor(renderer, 255, 220, 80, 255);
    text_at(x, y, "CUSTOMIZE");
    text_at(x + VALUE_COLUMN, y, view.loadout.character);
    y += LINE * 1.5f;
    for (int row = 0; row < shop.category_count; row++, y += LINE) {
        int category = shop.categories[row];
        int chosen = view.chosen[category];
        bool lit = (uint32_t)row == view.row;
        SDL_SetRenderDrawColor(renderer, 255, 255, 255, lit ? 255 : 150);
        if (lit) text_at(x, y, ">");
        text_at(x + 12, y, shop.category_names[category]);
        text_at(x + VALUE_COLUMN, y, chosen < 0 ? "(costume)" : shop.items[chosen].name);
    }
    SDL_SetRenderDrawColor(renderer, 120, 120, 130, 255);
    text_at(x, y + LINE, "LEFT/RIGHT: ITEM   RIGHT STICK: TURN   3: DONE   4: BACK");
}

static void read_target(void) {
    int64_t length = ow_load(T6_OUTFIT_TARGET, sizeof T6_OUTFIT_TARGET - 1, target, sizeof target - 1);
    target[length > 0 && length < (int64_t)sizeof target ? length : 0] = 0;
}

static void save_outfit(void) {
    if (!view.done || saved || !target[0]) return;
    saved = true;
    if (ow_save(target, (uint32_t)strlen(target), &view.loadout, sizeof view.loadout) != 0) ow_log(OW_STR("customize: the outfit did not save"));
}

OW_EXPORT(ow_init) int32_t init(void) {
    db = ow_db_open(DB_PATH, sizeof DB_PATH - 1);
    if (!db || !read_view() || t6_shop_load(db, view.loadout.character, &shop)) return 1;
    read_target();
    dress();
    return 0;
}

OW_EXPORT(ow_frame) void frame(float dt, uint32_t cmdbuf) {
    (void)cmdbuf;
    if (!read_view()) return;
    save_outfit();
    dress();
    read_stick();
    send_scene(dt);
    draw_rows();
}
