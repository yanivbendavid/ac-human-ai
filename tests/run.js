// Runs the Human AI test harness on fengari (a Lua VM written in JavaScript).
// Usage: node tests/run.js [scenario]      (needs `npm install` in tests/ first,
//        or FENGARI_PATH pointing at a fengari package)
const path = require('path');
const fengari = require(process.env.FENGARI_PATH || 'fengari');
const { lua, lauxlib, lualib, to_luastring } = fengari;

const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);

function setGlobalString(name, value) {
  lua.lua_pushstring(L, to_luastring(value));
  lua.lua_setglobal(L, to_luastring(name));
}

const root = path.resolve(__dirname, '..');
setGlobalString('APP_PATH', path.join(root, 'HumanAI.lua').replace(/\\/g, '/'));
setGlobalString('ONLY_SCENARIO', process.argv[2] || '');

const harness = path.join(__dirname, 'harness.lua').replace(/\\/g, '/');
const status = lauxlib.luaL_dofile(L, to_luastring(harness));
if (status !== lua.LUA_OK) {
  console.error(lua.lua_tojsstring(L, -1));
  process.exit(1);
}
lua.lua_getglobal(L, to_luastring('TEST_FAILURES'));
process.exit(lua.lua_tointeger(L, -1) > 0 ? 1 : 0);
