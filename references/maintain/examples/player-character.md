# 玩家角色本体示例 · 威尔逊（wilson）

本例节选自常规生存模式的角色实现，可配合[玩家角色本体模板](../../../assets/templates/player-character.md)阅读。源码位置均相对于游戏的 `scripts/` 目录。

## 基础属性与固有能力

### 三维上限在哪里设置？

`prefabs/wilson.lua:170` 把角色交给 `MakePlayerCharacter`。公共工厂先在主模拟设置三维，再调用角色的 `master_postinit`。威尔逊的回调直接沿用这些上限，因此修改某一角色时，需要先查它是否在这一步覆盖了默认值。见 `prefabs/player_common.lua:2611–2615、2756–2773、2922–2926`、`prefabs/wilson.lua:145–168`。

| 属性 | 未点技能的上限 | 公共工厂传入的值 | 组件实际写入 |
|---|---:|---|---|
| 生命 | 150 点 | `TUNING.WILSON_HEALTH` | `health:SetMaxHealth` 同时写入 `maxhealth`、`currenthealth`，随后按生命惩罚刷新。见 `components/health.lua:503–507`。 |
| 饥饿 | 150 点 | `TUNING.WILSON_HUNGER` | `hunger:SetMax` 同时写入 `max`、`current`。基础消耗另由 `SetRate` 设置。见 `components/hunger.lua:48–55`。 |
| 理智 | 200 点 | `TUNING.WILSON_SANITY` | `sanity:SetMax` 同时写入 `max`、`current`，再调用 `DoDelta(0)`。见 `components/sanity.lua:312–316`。 |

默认数值与导出常量见 `tuning.lua:38–41、118–122`。薇洛在自己的 `master_postinit` 中再次调用 `sanity:SetMax(TUNING.WILLOW_SANITY)`，使理智上限成为 120。模组只想改一个角色的出生上限，可在该角色自己的主模拟初始化回调中设置。若在游戏途中调用同一接口，当前值也会被重设。见 `prefabs/willow.lua:158–169`、`tuning.lua:3769`、`languages/chinese_s.po:352020–352022`。

### 胡须毛量怎样影响保温和剃取？

威尔逊的 `common_postinit` 添加 `bearded` 标签，`master_postinit` 装上 `beard`，指定奖品 `beardhair` 并注册三个生长回调。组件从零开始监听世界的 `cycles`。未暂停、未学生长技能时，每次日更新把 `daysgrowth` 加一。累计达到 4、8、16 时，`OnGrowShortBeard`、`OnGrowMediumBeard`、`OnGrowLongBeard` 分别切换外观，把当前毛量 `bits` **设为** 1、3、9。见 `prefabs/wilson.lua:75–78、95–130、152–158`、`components/beard.lua:1–34、48–60、69–78`、`tuning.lua:7614–7618`。

| 读取毛量的位置 | 长胡须（9 点毛量）在原版无技能时的结果 |
|---|---|
| `beard:GetInsulation()` → `temperature:GetInsulation()` | 每点毛量贡献 15，长胡须贡献 135。温度组件将 135 加到冬季保温、从夏季保温扣除，最终两项均以 0 为下限。只改该角色胡须的保温强度，可调其 `beard.insulation_factor`，保留原有生长阶段和毛量。见 `tuning.lua:19、2264`、`components/beard.lua:48–54、81–93`、`components/temperature.lua:274–278、302`。 |
| `ACTIONS.SHAVE` → `beard:Shave(doer, item)` | 一次剃取回退到中胡须，掉出 **6** 份胡须，即旧毛量 9 减新毛量 3。继续剃才依次掉 2、1 份。毛量已为 0 时返回 `false, "NOBITS"`。这一区别会影响修改单个生长阶段后的相邻两档产量。见 `actions.lua:2833–2842`、`components/beard.lua:107–155`。 |

复活走另一条路径。`ms_respawnedfromghost` 调用 `beard:Reset()`，清零进度和毛量，并经威尔逊的 `onreset` 清除胡须外观。模组直接调用 `Reset()` 也会清空胡须，但会跳过 `Shave` 的掉落、自剃理智回复和 `shaved` 事件。见 `components/beard.lua:38–57、144–165、172–180`、`prefabs/wilson.lua:90–92、152–154`。

### 培根煎蛋的亲和倍率加在哪里？

威尔逊的 `master_postinit` 把 `baconeggs` 在本角色的 `foodaffinity` 上登记为 1.2 倍。`edible:GetHunger(eater)` 取食用者的亲和倍率，乘在该份食物的饥饿收益上。无其他修正时，新鲜培根煎蛋的基础值 75 在此返回 90。实际补入多少还受角色剩余饥饿容量限制。给单个角色增加亲和时，可沿用 `AddPrefabAffinity`，无需修改全体角色共享的菜品定义。见 `prefabs/wilson.lua:145–152`、`preparedfoods.lua:172–181`、`tuning.lua:41、2063、2072`、`components/foodaffinity.lua:20–22、69–79、92–97`、`components/edible.lua:96–118`、`components/eater.lua:245–255`、`components/hunger.lua:107`。

## 技能树

`BuildAllData` 按角色载入技能定义并调用 `CreateSkillTreeFor`。威尔逊的树依次定义 `torch`、`alchemy`、`beard`、`allegiance` 四组。技能界面把组名转为大写，取 `STRINGS.SKILLTREE.PANELS` 的对应条目，简中标题依次为火炬、炼金术、胡须、亲和。调整前置关系时查角色技能文件里的 `connects` 与 `lock_open`。调整点完后的效果，要查节点回调或实际读取该技能的组件、物品和配方。见 `prefabs/skilltree_defs.lua:299–310`、`prefabs/skilltree_wilson.lua:3–8、297–324`、`widgets/redux/skilltreebuilder.lua:522–526`、`languages/chinese_s.po:366360–366367、366380–366382、366480–366482`。

| 威尔逊的分支 | 节点激活后改变哪项实现 |
|---|---|
| 胡须 | `wilson_beard_1` 至 `wilson_beard_3` 改 `GetInsulation` 的技能倍率。`wilson_beard_4` 至 `wilson_beard_6` 改 `OnDayComplete` 累加的额外生长进度，各支线取已学的最高档。`wilson_beard_7` 新增胡须袋，其生效条件见下文。见 `components/beard.lua:12–31、81–93`、`tuning.lua:7070–7077`。 |
| 火炬 | 火炬装备时按持有者技能刷新。前三档改变 `fueled.rate_modifiers` 中的燃料消耗倍率，接下来的三档改变火光的 `SetLightRange`。第七节点 `wilson_torch_7` 由角色的 `GetPointSpecialActions` 读取，右键使用同时带 `torch`、`special_action_toss` 的物品时提供 `ACTIONS.TOSS`。见 `prefabs/torch.lua:77–115、162–164`、`tuning.lua:7060–7067`、`prefabs/wilson.lua:29–44`。 |
| 炼金术 | 木材配方的 `builder_skill` 指向 `wilson_alchemy_1`，常规制造查询由 `builder:KnowsRecipe` 核对激活状态。学到该节点才开放这两条转化。若要改收率，查配方里的原料、`product` 和 `numtogive`。3 树枝换 1 木头，反向 1 木头换 2 树枝。见 `prefabs/skilltree_wilson.lua:16–29`、`recipes.lua:1462–1463`、`recipe.lua:133、229–231`、`components/builder.lua:841–848、875–880`。 |
| 亲和 | `wilson_allegiance_shadow` 和 `wilson_allegiance_lunar` 的锁互相排斥。暗影节点在 `onactivate` 登记对暗影来源的抗性和对月亮目标的伤害加成，`ondeactivate` 用同一来源撤销。月亮节点的作用方向相反。阵营专属配方另由 `builder_skill` 限定。见 `prefabs/skilltree_wilson.lua:360–409、431–479`、`recipes.lua:1495–1500`。 |

**胡须贮藏术何时生成袋子？** 已激活的 `beard1` 标签节点达到三个时，`wilson_beard_lock_1.lock_open` 才打开通向 `wilson_beard_7` 的连线。真正点下贮藏术时，`onactivate` 调用 `UpdateBeardInventory()`。该函数再次核对节点与毛量，按 9、3、1 从高到低选择胡须袋。刚剃光时点技能，刷新仍没有袋。以后某次日更新达到短胡须、毛量增至 1 时，胡须槽为空就会装备 `beard_sack_1`。这样修改开锁所需点数和修改发袋所需毛量，各有独立的设置点。见 `prefabs/skilltree_wilson.lua:297–324`、`components/beard.lua:7–34、253–281`。

## 验证记录

依据 Steam build `26797476` 静态核对公共工厂、威尔逊与薇洛的角色回调、胡须与温度组件、食物亲和结算及四组技能的实现。文中的保温值、剃取数量和食物收益均据源码推导。未做游戏运行验证。
