#include "PluginLua.h"

#include <stdlib.h>
#include <string.h>

#include "lauxlib.h"
#include "lua.h"
#include "lualib.h"

struct PluginLua {
    lua_State *state;
    PluginLuaCallbacks callbacks;
    bool isLoading;
    /// The position of the last error. The file is a copy, because Lua can free its own.
    char *errorFile;
    int errorLine;
    bool hasErrorPosition;
};

typedef struct {
    PluginLua *plugin;
    const char *folder;
    const char *file;
} LoadArguments;

static void setErrorPosition(PluginLua *plugin, const char *file, int line) {
    free(plugin->errorFile);
    plugin->errorFile = file ? strdup(file) : NULL;
    plugin->errorLine = line;
    plugin->hasErrorPosition = true;
}

/// Finds the innermost function on the stack that comes from a file. Functions in C and code from strings have none.
static bool findFilePosition(lua_State *L, lua_Debug *frame) {
    for (int level = 0; lua_getstack(L, level, frame); level++) {
        lua_getinfo(L, "Sl", frame);
        if (frame->source[0] == '@' && frame->currentline > 0) return true;
    }
    return false;
}

static PluginLuaPosition callPosition(lua_State *L) {
    lua_Debug frame;
    if (!findFilePosition(L, &frame)) return (PluginLuaPosition){NULL, 0};
    // The running function keeps its source alive.
    return (PluginLuaPosition){frame.source + 1, frame.currentline};
}

/// Runs while the stack of the error still exists.
static int handleError(lua_State *L) {
    PluginLua *plugin = lua_touserdata(L, lua_upvalueindex(1));
    if (!lua_isstring(L, 1) && !luaL_callmeta(L, 1, "__tostring")) {
        lua_pushfstring(L, "(error object is a %s value)", luaL_typename(L, 1));
    }
    if (plugin->hasErrorPosition) return 1;
    lua_Debug frame;
    if (!findFilePosition(L, &frame)) return 1;
    setErrorPosition(plugin, frame.source + 1, frame.currentline);

    const char *message = lua_tostring(L, -1);
    const char *prefix = lua_pushfstring(L, "%s:%d: ", frame.short_src, frame.currentline);
    if (message && strncmp(message, prefix, strlen(prefix)) == 0) {
        lua_pushstring(L, message + strlen(prefix));
    } else {
        lua_pop(L, 1);
    }
    return 1;
}

static PluginLuaText textAt(lua_State *L, int index) {
    PluginLuaText text;
    text.bytes = lua_tolstring(L, index, &text.length);
    return text;
}

static PluginLuaText textArgument(lua_State *L, int index) {
    luaL_checktype(L, index, LUA_TSTRING);
    return textAt(L, index);
}

static PluginLua *loadingPlugin(lua_State *L, const char *function) {
    PluginLua *plugin = lua_touserdata(L, lua_upvalueindex(1));
    if (!plugin->isLoading) luaL_error(L, "quetzal.%s works only while init.lua runs", function);
    return plugin;
}

static int addCommand(lua_State *L) {
    PluginLua *plugin = loadingPlugin(L, "command");
    PluginLuaText name = textArgument(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    if (lua_getfield(L, 2, "title") != LUA_TSTRING) return luaL_argerror(L, 2, "title must be a string");
    PluginLuaText title = textAt(L, -1);
    if (lua_getfield(L, 2, "run") != LUA_TFUNCTION) return luaL_argerror(L, 2, "run must be a function");
    int function = luaL_ref(L, LUA_REGISTRYINDEX);

    char message[PluginLuaMessageSize] = "";
    if (!plugin->callbacks.addCommand(plugin->callbacks.context, name, title, function, callPosition(L), message)) {
        return luaL_error(L, "%s", message);
    }
    return 0;
}

static int addKey(lua_State *L) {
    PluginLua *plugin = loadingPlugin(L, "key");
    PluginLuaText key = textArgument(L, 1);
    PluginLuaText command = textArgument(L, 2);
    PluginLuaText *places = NULL;
    size_t placeCount = 0;
    if (!lua_isnoneornil(L, 3)) {
        luaL_checktype(L, 3, LUA_TTABLE);
        int type = lua_getfield(L, 3, "place");
        int place = lua_gettop(L);
        if (type == LUA_TSTRING) {
            places = lua_newuserdatauv(L, sizeof(PluginLuaText), 0);
            places[placeCount++] = textAt(L, place);
        } else if (type == LUA_TTABLE) {
            lua_Unsigned count = lua_rawlen(L, place);
            places = lua_newuserdatauv(L, (size_t)(count + 1) * sizeof(PluginLuaText), 0);
            while (placeCount < count) {
                if (lua_rawgeti(L, place, (lua_Integer)placeCount + 1) != LUA_TSTRING) {
                    return luaL_argerror(L, 3, "place must be a name or a list of names");
                }
                places[placeCount++] = textAt(L, -1);
                // The table keeps the string alive.
                lua_pop(L, 1);
            }
        } else if (type != LUA_TNIL) {
            return luaL_argerror(L, 3, "place must be a name or a list of names");
        }
    }

    char message[PluginLuaMessageSize] = "";
    if (!plugin->callbacks.addKey(plugin->callbacks.context, key, command, places, placeCount, callPosition(L), message)) {
        return luaL_error(L, "%s", message);
    }
    return 0;
}

/// Lua gives the position of a syntax error only in its message, after the file's path, which it shortens.
static void takeSyntaxErrorPosition(lua_State *L, PluginLua *plugin, const char *file) {
    setErrorPosition(plugin, file, 0);
    size_t length;
    const char *message = lua_tolstring(L, -1, &length);
    size_t pathLength = strlen(file);
    if (pathLength > LUA_IDSIZE - 1) pathLength = LUA_IDSIZE - 1;
    if (!message || length <= pathLength || message[pathLength] != ':') return;
    char *end;
    long line = strtol(message + pathLength + 1, &end, 10);
    if (line <= 0 || strncmp(end, ": ", 2) != 0) return;
    plugin->errorLine = (int)line;
    lua_pushstring(L, end + 2);
}

static int load(lua_State *L) {
    LoadArguments *arguments = lua_touserdata(L, 1);
    PluginLua *plugin = arguments->plugin;
    luaL_openlibs(L);

    lua_getglobal(L, "package");
    lua_getfield(L, -1, "path");
    lua_pushfstring(L, "%s/?.lua;%s/?/init.lua;%s", arguments->folder, arguments->folder, lua_tostring(L, -1));
    lua_setfield(L, -3, "path");

    static const luaL_Reg functions[] = {{"command", addCommand}, {"key", addKey}, {NULL, NULL}};
    luaL_newlibtable(L, functions);
    lua_pushlightuserdata(L, plugin);
    luaL_setfuncs(L, functions, 1);
    lua_setglobal(L, "quetzal");

    int status = luaL_loadfile(L, arguments->file);
    if (status == LUA_ERRSYNTAX) takeSyntaxErrorPosition(L, plugin, arguments->file);
    if (status == LUA_ERRFILE) setErrorPosition(plugin, arguments->file, 0);
    if (status != LUA_OK) return lua_error(L);
    lua_call(L, 0, 0);
    return 0;
}

static int run(lua_State *L) {
    int *function = lua_touserdata(L, 1);
    lua_rawgeti(L, LUA_REGISTRYINDEX, *function);
    lua_newtable(L);
    lua_call(L, 1, 0);
    return 0;
}

static int installErrorHandler(lua_State *L) {
    lua_pushcclosure(L, handleError, 1);
    return 1;
}

/// The error handler stays at the bottom of the stack.
static bool call(PluginLua *plugin, lua_CFunction function, void *argument, PluginLuaError *error) {
    lua_State *L = plugin->state;
    lua_settop(L, 1);
    plugin->hasErrorPosition = false;
    lua_pushcfunction(L, function);
    lua_pushlightuserdata(L, argument);
    if (lua_pcall(L, 1, 0, 1) == LUA_OK) return true;

    error->position = plugin->hasErrorPosition ? (PluginLuaPosition){plugin->errorFile, plugin->errorLine}
                                               : (PluginLuaPosition){NULL, 0};
    // Lua's own error for a failing error handler can be any value, and converting it could raise another error.
    if (lua_type(L, -1) == LUA_TSTRING) {
        error->message = textAt(L, -1);
    } else {
        error->message = (PluginLuaText){"unknown error", strlen("unknown error")};
    }
    return false;
}

PluginLua *PluginLuaCreate(PluginLuaCallbacks callbacks) {
    PluginLua *plugin = calloc(1, sizeof(PluginLua));
    if (!plugin) return NULL;
    plugin->callbacks = callbacks;
    plugin->state = luaL_newstate();
    if (!plugin->state) {
        free(plugin);
        return NULL;
    }
    lua_pushcfunction(plugin->state, installErrorHandler);
    lua_pushlightuserdata(plugin->state, plugin);
    if (lua_pcall(plugin->state, 1, 1, 0) != LUA_OK) {
        PluginLuaClose(plugin);
        return NULL;
    }
    return plugin;
}

void PluginLuaClose(PluginLua *plugin) {
    lua_close(plugin->state);
    free(plugin->errorFile);
    free(plugin);
}

bool PluginLuaLoad(PluginLua *plugin, const char *folder, const char *file, PluginLuaError *error) {
    LoadArguments arguments = {plugin, folder, file};
    plugin->isLoading = true;
    bool succeeded = call(plugin, load, &arguments, error);
    plugin->isLoading = false;
    return succeeded;
}

bool PluginLuaRun(PluginLua *plugin, int function, PluginLuaError *error) {
    return call(plugin, run, &function, error);
}
