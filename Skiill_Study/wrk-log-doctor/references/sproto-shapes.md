# sproto 数据形状约定

> 版本戳：建立 2026-10 | 最后核对 2026-12-03 | 状态：有效（协议形状属基础设施，变动少）
>
> 使用纪律：协议若升级过，先核对 `.sproto` 声明再引用本文件的形状清单。

c2s/s2c 的 `.sproto` 里，字段写法直接决定 Lua 侧解码后的形状。写错形状是真机上反复踩过的坑。

## 三种形状

| 声明 | 解码形状 | Lua 侧正确写法 |
|------|----------|----------------|
| `*Type(keyField)` | 带主键数组 → `{[key]=struct}` | `{[key]={...}, ...}` |
| `*Type()`（空括号） | **map** → `{[k]=v}` | `{[键]=值}` |
| `*uint64` / `*uint32` / `*integer`（无括号） | 普通数组 | `{1,2,3}` |

## map 的判定与坑

`sprotoparser` 见 `key==""` 就标 `map=1`，并取最小 tag 字段作 key。C 层编码时用 `lua_next` 迭代，所以 Lua 侧**必须**写成 `{[键]=值}`。

写成数组 `{{id=..,num=..}}` 会报：

```
.num[0] is not an integer (Is a table)
```

已确认是 map 的常用字段：

- `addTroop.army`（ComArmyIdAndNum）
- `addTroop.heros`（ComUint32Uint32）
- `troopSpeedUp.items2use`
- `moveCastle.resExchanges`
- `syncLoginData.army`
- `world.scenes`（ComIntInt）
- `lordKillNormalMonsterStat`
- `attribute`

## 对同步合并函数的要求

`merge_snapshot` / `merge_stat_map` / `update_sync_module_data` 一律**形态无关**，不能用 `ipairs` 假设数组。数组和 map 都要能正确处理。

## Lua 局部函数必须先定义后使用

`sync_data.lua` 里 `entry_key` 曾写在 `update_sync_module_data` 之后，函数体里引用它就退化成全局 nil，导致**每条** `syncPlayerInfo` 推送都抛 `attempt to call a nil value`，增量同步全废。

同类工具函数放文件前部，别依赖"后面定义"。

## 64 位 id 绝不能过浮点

`as_int()` 老写法 `math.floor(v + 0.5)` 会把 64 位整型 id 变成 double：5.5e18 量级在 double 里只能表示 1024 的倍数，相邻场景对象 id 会撞成同一个键（AOI 池只留下 1 个对象，`addTroop` 目标全错）。

`scene_aoi.lua` 与 `scene_task.lua` 的 `as_int` 已改为：

```lua
if math.type(v) == "integer" then return v end
```

新增同类工具函数照抄这个写法。
