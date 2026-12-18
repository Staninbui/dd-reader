# 用 Gemini 网页生成猫咪和狗狗

每个角色要生成 5 张图：先 1 张定妆图，再 4 张动作条（待机、走路、跑步、跳一下）。两个角色一共 10 张。

参考图都在 `Resources/Pixel/cards/`，是 nb3-pixel-character-craft 的 CC0 骨架（commit c4c31ea）。

## 步骤

1. 打开 Gemini 网页，新开一个对话，选能生成图片的模式。
2. **定妆图**：上传 `cards/ref_pose_idle_R.png`，贴下面的「定妆图提示词」。挑一张最满意的，用「下载」保存原尺寸，命名 `cat_ref1.png`（狗狗是 `dog_ref1.png`）。
3. **动作条**：在同一个对话里，每次上传两张图：第 1 张是刚才的定妆图，第 2 张是对应的骨架条 `cards/ref2_<动作>_R_1x4.png`，再贴「动作条提示词」。动作按 idle、walk、run、jump 各做一次，分别保存成 `cat_idle.png`、`cat_walk.png`、`cat_run.png`、`cat_jump.png`。
4. 换狗狗重复一遍。建议狗狗另开一个新对话，免得串了猫咪的样子。
5. 把这 10 张图发回给 Claude，切图、拼表、放进程序的事交给 Claude。

小提示：
- 背景要是纯洋红色（#FF00FF），4 个小人排成一排、都朝右。不对就重新生成一次。
- 四帧之间头和头发要一模一样，只有手脚在动。头发闪动或者脸变了的，重来一次。
- 角上有 Gemini 的小标志没关系，切图时会去掉。
- 免费账号每天能生成的图有限，可能要分两天做完。

## 定妆图提示词

猫咪：

```text
Redesign the greyscale mannequin in Image 1 into a brand-new original character. Keep Image 1's
EXACT camera angle (side view facing RIGHT), exact pose, exact head-to-body ratio and silhouette size.

Pure 2D retro pixel-art game character sprite, crisp 1:1 hard-edged pixel blocks on a 100% flat
solid pure magenta (#FF00FF) background. ZERO anti-aliasing, ZERO blur, ZERO gradients, ZERO drop
shadow, ZERO background props or text.

Character: a cute cat girl reading companion. Fluffy ginger-orange bob hair with two faint darker
tabby stripes, upright orange cat ears with pink inner ears, a curled ginger tail with a cream tip.
Oversized cream knit sweater with long sleeves, a small teal ribbon with a tiny gold bell at the
collar, dark brown shorts, warm brown shoes. Signature colors: ginger orange, cream, teal, brown.

Proportions: ~1.8-head super-deformed 2D side-scroller chibi (~54-58 virtual pixel blocks tall,
huge wide head = 50% height, slim narrow body, chubby rounded hands, flat horizontal shoes).
Face rule: bright porcelain skin with soft rosy cheeks, big glossy amber anime eyes with white
specular shine, tiny cute 1-2px neutral closed dot mouth (NO wide teeth grin), glossy horizontal
hair highlight band, crisp 1px PURE SOLID BLACK (#000000) outer outline around all hair, ears,
tail, head, hands, body and shoes.
Pixel craft: 3-4 flat shading tones per material, consistent top-left key light, instantly
readable silhouette at 64x64 game scale. Square 1:1 image.
```

狗狗（同上，只把 Character 和眼睛颜色换掉）：

```text
Redesign the greyscale mannequin in Image 1 into a brand-new original character. Keep Image 1's
EXACT camera angle (side view facing RIGHT), exact pose, exact head-to-body ratio and silhouette size.

Pure 2D retro pixel-art game character sprite, crisp 1:1 hard-edged pixel blocks on a 100% flat
solid pure magenta (#FF00FF) background. ZERO anti-aliasing, ZERO blur, ZERO gradients, ZERO drop
shadow, ZERO background props or text.

Character: a cheerful puppy girl reading companion. Soft caramel-beige wavy hair to the chin,
long floppy chocolate-brown dog ears hanging down beside the cheeks, a fluffy caramel tail with a
cream tip raised in a happy wag. Red bandana scarf tied at the neck, white short-sleeve top, navy
blue overall shorts, red sneakers. Signature colors: caramel beige, chocolate brown, red, navy.

Proportions: ~1.8-head super-deformed 2D side-scroller chibi (~54-58 virtual pixel blocks tall,
huge wide head = 50% height, slim narrow body, chubby rounded hands, flat horizontal shoes).
Face rule: bright porcelain skin with soft rosy cheeks, big glossy warm brown anime eyes with white
specular shine, tiny cute 1-2px neutral closed dot mouth (NO wide teeth grin), glossy horizontal
hair highlight band, crisp 1px PURE SOLID BLACK (#000000) outer outline around all hair, ears,
tail, head, hands, body and shoes.
Pixel craft: 3-4 flat shading tones per material, consistent top-left key light, instantly
readable silhouette at 64x64 game scale. Square 1:1 image.
```

想要猫头、狗头的小动物（而不是猫耳、狗耳的女孩），把 Character 第一句换成
`a cute anthropomorphic ginger cat standing upright on two legs, with a round cat face and muzzle`
（狗狗换成 `a cute anthropomorphic caramel puppy standing upright on two legs, with a round puppy face and muzzle`），
再把 Face rule 里的 `bright porcelain skin` 换成 `soft fur`。

## 动作条提示词

四个动作共用一段，只改第一行的 `<动作>` 和对应的一条动作说明。

```text
Generate a wide 16:9 high-res crisp 2D side-scroller chibi pixel-art sprite sheet with
4 characters in a single horizontal row (1x4) on a completely flat, solid pure magenta (#FF00FF)
background. Cycle: <动作>.

Stamp the exact super-deformed chibi character from Image 1 onto the EXACT 4 poses, positions,
proportions, limb angles, chubby rounded hands, flat horizontal shoes and vertical positions of the
4 greyscale mannequins in Image 2 (all 4 frames facing RIGHT). Match Image 2's frame spacing and
each frame's height pixel-for-pixel.

RULES:
1. <动作说明>
2. ZERO HAIR SHIMMER LOCK: keep the head, face, ears, hair outline and hair highlight band 100%
   PIXEL-IDENTICAL across all 4 frames. Never redraw or shift hair highlights between frames.
3. Keep the tail attached in the same place on every frame; it may sway slightly.
4. Both chubby hands stay bright and clearly visible outside the hair and clothes, with crisp 1px
   solid black outlines.
5. Pure crisp hand-pixeled 2D pixel art matching Image 2's exact 192x108 virtual pixel grid,
   1px pure black (#000000) outer outline around all hair, ears, tail, body and shoes. ZERO blur,
   ZERO anti-aliasing, ZERO drop shadows, ZERO ground line, ZERO text. Flat #FF00FF magenta
   everywhere outside the sprites.
```

`<动作>` 和 `<动作说明>` 按下面替换：

- **idle**：`IDLE breathing loop. Feet stay planted; only a gentle 1px body rise and fall exactly as in Image 2.`
- **walk**：`WALK loop with a symmetric 1px bounce. Frames 1 and 3 are 1px HIGHER; frames 2 and 4 are 1px LOWER. Wide flat scissor strides exactly as in Image 2; on frames 1 and 3 the front hand sticks out in front of the torso and the back hand behind the hip.`
- **run**：`RUN loop. Copy Image 2's longer strides, bent swinging arms and each frame's exact height.`
- **jump**：`JUMP. Frame 1 crouch, frame 2 takeoff, frame 3 airborne at the top, frame 4 landing. Copy each frame's exact height from Image 2.`
