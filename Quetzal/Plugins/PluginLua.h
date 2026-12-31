#ifndef PluginLua_h
#define PluginLua_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Every Lua error is raised and caught in PluginLua.c. Lua raises errors with longjmp, which must not skip Swift frames.

#pragma clang assume_nonnull begin

typedef struct PluginLua PluginLua;

/// bytes can be null when length is 0.
typedef struct {
    const char *_Nullable bytes;
    size_t length;
} PluginLuaText;

typedef enum {
    PluginLuaNil,
    PluginLuaBoolean,
    PluginLuaInteger,
    PluginLuaNumber,
    PluginLuaString,
    /// integer is the number of fields. A key and a value follow for each.
    PluginLuaTable,
    /// text names a type that can't be converted.
    PluginLuaUnsupported
} PluginLuaKind;

/// One value of a flat list, in which a table comes before its fields. Only the member for its kind is set.
typedef struct {
    PluginLuaKind kind;
    bool boolean;
    int64_t integer;
    double number;
    PluginLuaText text;
} PluginLuaValue;

/// How deep tables from Lua can be nested. A list of values ends at a table below that.
enum { PluginLuaMaxDepth = 32 };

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

/// A callback that returns false makes a Lua error at the call. Those that take message write it first.
typedef struct {
    void *context;
    /// function identifies the command's Lua function for PluginLuaRun.
    bool (*addCommand)(void *context, PluginLuaText name, PluginLuaText title, int function, PluginLuaPosition position,
                       char *message);
    /// places is null when the key names no place. arguments is one nil when it has none.
    bool (*addKey)(void *context, PluginLuaText key, PluginLuaText command, const PluginLuaText *_Nullable places,
                   size_t placeCount, const PluginLuaValue *arguments, size_t argumentCount, PluginLuaPosition position,
                   char *message);
    /// function identifies the event's Lua function for PluginLuaRun.
    bool (*addHandler)(void *context, PluginLuaText event, int function, char *message);
    /// Waits for the built-in command. result is the command's result or, when it returns false, the error's table. It
    /// stays valid until the next call of a callback.
    bool (*invoke)(void *context, PluginLuaText command, const PluginLuaValue *arguments, size_t argumentCount,
                   const PluginLuaValue *_Nullable *_Nonnull result);
} PluginLuaCallbacks;

/// Returns null when there isn't enough memory.
PluginLua *_Nullable PluginLuaCreate(PluginLuaCallbacks callbacks);
void PluginLuaClose(PluginLua *plugin);

/// Runs file with folder as the first place where require looks. addCommand, addKey, and addHandler are called only
/// while it runs.
bool PluginLuaLoad(PluginLua *plugin, const char *folder, const char *file, PluginLuaError *error);
/// Calls function with a ctx whose invoke works until the function ends. event is the table with the fields that ctx
/// also has, or null. It has to stay valid until this returns.
bool PluginLuaRun(PluginLua *plugin, int function, const PluginLuaValue *_Nullable event, PluginLuaError *error);

#pragma clang assume_nonnull end

#endif
