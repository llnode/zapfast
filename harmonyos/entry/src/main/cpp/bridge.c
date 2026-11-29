#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <napi/native_api.h>

extern bool wa_start(const char *directory, const uint8_t *key, const char *phone);
extern bool wa_stop(void);
extern bool wa_shell_action(const char *kind, const char *value);
extern bool wa_group_info(const char *chat);
extern bool wa_load_avatar(const char *target);
extern bool wa_load_chat(const char *chat, bool older);
extern bool wa_send_attachment(const char *chat, const char *payload, const uint8_t *data, size_t length);
extern bool wa_send_photo(const char *chat, const char *text, const uint8_t *image, size_t length, const char *reply);
extern bool wa_send_reply(const char *chat, const char *text, const char *reply);
extern bool wa_send(const char *chat, const char *message);
extern char *wa_notifications(const char *reading);
extern char *wa_snapshot(uint32_t revision);
extern void wa_free(char *value);

static bool read_string(napi_env env, napi_value value, char *output, size_t capacity)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, NULL, 0, &length) != napi_ok || length >= capacity) {
        return false;
    }
    size_t copied = 0;
    return napi_get_value_string_utf8(env, value, output, capacity, &copied) == napi_ok &&
        copied == length && strlen(output) == length;
}

static napi_value boolean(napi_env env, bool value)
{
    napi_value result = NULL;
    napi_get_boolean(env, value, &result);
    return result;
}

static napi_value start(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3];
    char directory[4096];
    char phone[16];
    void *key = NULL;
    size_t key_length = 0;
    napi_typedarray_type key_type;
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 3 ||
        !read_string(env, argv[0], directory, sizeof(directory)) ||
        !read_string(env, argv[2], phone, sizeof(phone)) ||
        napi_get_typedarray_info(env, argv[1], &key_type, &key_length, &key, NULL, NULL) != napi_ok ||
        key_type != napi_uint8_array || key_length != 32 || key == NULL) {
        return boolean(env, false);
    }
    return boolean(env, wa_start(directory, key, phone));
}

static napi_value stop(napi_env env, napi_callback_info info)
{
    (void)info;
    return boolean(env, wa_stop());
}

static napi_value send_text(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    char chat[256];
    char text[16385];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 2 ||
        !read_string(env, argv[0], chat, sizeof(chat)) ||
        !read_string(env, argv[1], text, sizeof(text))) {
        return boolean(env, false);
    }
    return boolean(env, wa_send(chat, text));
}

static napi_value send_reply(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3];
    char chat[256];
    char text[16385];
    char reply[1024];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 3 ||
        !read_string(env, argv[0], chat, sizeof(chat)) || !read_string(env, argv[1], text, sizeof(text)) ||
        !read_string(env, argv[2], reply, sizeof(reply))) {
        return boolean(env, false);
    }
    return boolean(env, wa_send_reply(chat, text, reply));
}

static napi_value send_attachment(napi_env env, napi_callback_info info)
{
    // The structured payload can include a video thumbnail in addition to a caption.
    const size_t max_payload_bytes = 128 * 1024;
    size_t argc = 3;
    napi_value argv[3];
    char chat[256];
    size_t payload_length = 0;
    void *bytes = NULL;
    size_t length = 0;
    napi_typedarray_type type;
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 3 ||
        !read_string(env, argv[0], chat, sizeof(chat)) ||
        napi_get_value_string_utf8(env, argv[1], NULL, 0, &payload_length) != napi_ok ||
        payload_length == 0 || payload_length > max_payload_bytes ||
        napi_get_typedarray_info(env, argv[2], &type, &length, &bytes, NULL, NULL) != napi_ok ||
        type != napi_uint8_array) {
        return boolean(env, false);
    }
    char *payload = malloc(payload_length + 1);
    if (payload == NULL) {
        return boolean(env, false);
    }
    bool accepted = read_string(env, argv[1], payload, payload_length + 1) &&
        wa_send_attachment(chat, payload, bytes, length);
    free(payload);
    return boolean(env, accepted);
}

static napi_value send_photo(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    char chat[256];
    char text[16385];
    char reply[1024];
    void *bytes = NULL;
    size_t length = 0;
    napi_typedarray_type type;
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 4 ||
        !read_string(env, argv[0], chat, sizeof(chat)) || !read_string(env, argv[1], text, sizeof(text)) ||
        napi_get_typedarray_info(env, argv[2], &type, &length, &bytes, NULL, NULL) != napi_ok ||
        !read_string(env, argv[3], reply, sizeof(reply)) ||
        type != napi_uint8_array || bytes == NULL) {
        return boolean(env, false);
    }
    return boolean(env, wa_send_photo(chat, text, bytes, length, reply));
}

static napi_value shell_action(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    char kind[32];
    char value[32768];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 2 ||
        !read_string(env, argv[0], kind, sizeof(kind)) || !read_string(env, argv[1], value, sizeof(value))) {
        return boolean(env, false);
    }
    return boolean(env, wa_shell_action(kind, value));
}

static napi_value group_info(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    char chat[256];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 1 ||
        !read_string(env, argv[0], chat, sizeof(chat))) {
        return boolean(env, false);
    }
    return boolean(env, wa_group_info(chat));
}

static napi_value load_avatar(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    char target[256];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 1 ||
        !read_string(env, argv[0], target, sizeof(target))) {
        return boolean(env, false);
    }
    return boolean(env, wa_load_avatar(target));
}

static napi_value load_chat(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    char chat[256];
    bool older = false;
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 2 ||
        !read_string(env, argv[0], chat, sizeof(chat)) ||
        napi_get_value_bool(env, argv[1], &older) != napi_ok) {
        return boolean(env, false);
    }
    return boolean(env, wa_load_chat(chat, older));
}

static napi_value snapshot(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    uint32_t revision = 0;
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) == napi_ok && argc == 1) {
        napi_get_value_uint32(env, argv[0], &revision);
    }
    char *json = wa_snapshot(revision);
    napi_value result = NULL;
    napi_create_string_utf8(env, json == NULL ? "" : json, NAPI_AUTO_LENGTH, &result);
    wa_free(json);
    return result;
}

static napi_value notifications(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    char reading[256];
    if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 1 ||
        !read_string(env, argv[0], reading, sizeof(reading))) {
        return NULL;
    }
    char *json = wa_notifications(reading);
    napi_value result = NULL;
    napi_create_string_utf8(env, json == NULL ? "" : json, NAPI_AUTO_LENGTH, &result);
    wa_free(json);
    return result;
}

static napi_value initialize(napi_env env, napi_value exports)
{
    const napi_property_descriptor methods[] = {
        { "start", NULL, start, NULL, NULL, NULL, napi_default, NULL },
        { "stop", NULL, stop, NULL, NULL, NULL, napi_default, NULL },
        { "sendReply", NULL, send_reply, NULL, NULL, NULL, napi_default, NULL },
        { "sendAttachment", NULL, send_attachment, NULL, NULL, NULL, napi_default, NULL },
        { "sendPhoto", NULL, send_photo, NULL, NULL, NULL, napi_default, NULL },
        { "shellAction", NULL, shell_action, NULL, NULL, NULL, napi_default, NULL },
        { "groupInfo", NULL, group_info, NULL, NULL, NULL, napi_default, NULL },
        { "loadAvatar", NULL, load_avatar, NULL, NULL, NULL, napi_default, NULL },
        { "loadChat", NULL, load_chat, NULL, NULL, NULL, napi_default, NULL },
        { "send", NULL, send_text, NULL, NULL, NULL, napi_default, NULL },
        { "notifications", NULL, notifications, NULL, NULL, NULL, napi_default, NULL },
        { "snapshot", NULL, snapshot, NULL, NULL, NULL, napi_default, NULL },
    };
    if (napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods) != napi_ok) {
        return NULL;
    }
    return exports;
}

static napi_module module = {
    .nm_version = 1,
    .nm_register_func = initialize,
    .nm_modname = "whatsaqq",
};

__attribute__((constructor)) static void register_module(void)
{
    napi_module_register(&module);
}
