#ifndef PluginLua_h
#define PluginLua_h

#include <stdbool.h>
#include <stddef.h>

// Every Lua error is raised and caught in PluginLua.c. Lua raises errors with longjmp, which must not skip Swift frames.

#pragma clang assume_nonnull begin

typedef struct PluginLua PluginLua;

typedef struct {
    const char *bytes;
    size_t length;
} PluginLuaText;

/// Where Lua code runs. file is null and line is 0 when they are unknown.
typedef struct {
    const char *_Nullable file;
    int line;
} PluginLuaPosition;

/// Valid until the next call with the same PluginLua.
typedef struct {
    PluginLuaPosition position;
    PluginLuaText message;
} PluginLuaError;

/// Room for a callback's message, including the null at its end.
enum { PluginLuaMessageSize = 512 };

/// Each callback returns false after writing a message, which becomes a Lua error at the call.
typedef struct {
    void *context;
    /// function identifies the command's Lua function for PluginLuaRun.
    bool (*addCommand)(void *context, PluginLuaText name, PluginLuaText title, int function, PluginLuaPosition position,
                       char *message);
    /// places is null when the key names no place.
    bool (*addKey)(void *context, PluginLuaText key, PluginLuaText command, const PluginLuaText *_Nullable places,
                   size_t placeCount, PluginLuaPosition position, char *message);
} PluginLuaCallbacks;

/// Returns null when there isn't enough memory.
PluginLua *_Nullable PluginLuaCreate(PluginLuaCallbacks callbacks);
void PluginLuaClose(PluginLua *plugin);

/// Runs file with folder as the first place where require looks. The callbacks are called only while it runs.
bool PluginLuaLoad(PluginLua *plugin, const char *folder, const char *file, PluginLuaError *error);
bool PluginLuaRun(PluginLua *plugin, int function, PluginLuaError *error);

#pragma clang assume_nonnull end

#endif
