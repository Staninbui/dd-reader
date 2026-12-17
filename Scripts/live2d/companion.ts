// DD Reader · Live2D companion prototype (web side).
//
// Runs inside the WKWebView of the companion panel. It is bundled on the
// reader's own Mac by Scripts/setup-live2d.sh together with the Cubism
// framework from the Cubism SDK for Web that the reader downloaded; neither the
// SDK nor any model is part of this repository.
//
// Swift talks to this page through `window.ddr` and listens on the `ddr`
// message handler.

import { CubismDefaultParameterId } from '@framework/cubismdefaultparameterid';
import { CubismModelSettingJson } from '@framework/cubismmodelsettingjson';
import { ICubismModelSetting } from '@framework/icubismmodelsetting';
import { CubismIdHandle } from '@framework/id/cubismid';
import { CubismFramework, LogLevel, Option } from '@framework/live2dcubismframework';
import { CubismMatrix44 } from '@framework/math/cubismmatrix44';
import { CubismUserModel } from '@framework/model/cubismusermodel';
import { ACubismMotion } from '@framework/motion/acubismmotion';
import { CubismMotion } from '@framework/motion/cubismmotion';
import { CubismEyeBlink } from '@framework/effect/cubismeyeblink';
import { BreathParameterData, CubismBreath } from '@framework/effect/cubismbreath';
import { CubismLook, LookParameterData } from '@framework/effect/cubismlook';
import { CubismUpdateScheduler } from '@framework/motion/cubismupdatescheduler';
import { CubismBreathUpdater } from '@framework/motion/cubismbreathupdater';
import { CubismLookUpdater } from '@framework/motion/cubismlookupdater';
import { CubismEyeBlinkUpdater } from '@framework/motion/cubismeyeblinkupdater';
import { CubismExpressionUpdater } from '@framework/motion/cubismexpressionupdater';
import { CubismPhysicsUpdater } from '@framework/motion/cubismphysicsupdater';
import { CubismPoseUpdater } from '@framework/motion/cubismposeupdater';
import { CubismLipSyncUpdater } from '@framework/motion/cubismlipsyncupdater';
import { IParameterProvider } from '@framework/motion/iparameterprovider';
import { CubismWebGLOffscreenManager } from '@framework/rendering/cubismoffscreenmanager';

// MARK: - Bridge

type Outgoing =
  | { type: 'ready' }
  | { type: 'loaded'; model: string; expressions: string[]; motions: Record<string, number>; loadMs: number; textures: number }
  | { type: 'fps'; value: number }
  | { type: 'error'; message: string }
  | { type: 'log'; message: string };

function post(message: Outgoing): void {
  const handler = (window as any).webkit?.messageHandlers?.ddr;
  if (handler) handler.postMessage(message);
  else console.log('[ddr]', JSON.stringify(message));
}

async function fetchBuffer(url: string): Promise<ArrayBuffer> {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`读取失败：${url}（${response.status}）`);
  return response.arrayBuffer();
}

// MARK: - Mouth level from Swift

/** Swift sends the playback level; this eases it so the mouth does not flicker. */
class MouthLevel extends IParameterProvider {
  target = 0;
  value = 0;

  update(deltaTimeSeconds = 1 / 60): boolean {
    const rate = this.target > this.value ? 30 : 12; // open fast, close a little slower
    this.value += (this.target - this.value) * Math.min(1, deltaTimeSeconds * rate);
    return true;
  }

  getParameter(): number {
    return this.value;
  }
}

// MARK: - Model

const PriorityIdle = 1;
const PriorityNormal = 2;
const PriorityForce = 3;

class CompanionModel extends CubismUserModel {
  readonly mouth = new MouthLevel();
  private setting: ICubismModelSetting | null = null;
  private home = '';
  private scheduler = new CubismUpdateScheduler();
  private look: CubismLook | null = null;
  private motionUpdated = false;
  private eyeBlinkIds: CubismIdHandle[] = [];
  private lipSyncIds: CubismIdHandle[] = [];
  private motions = new Map<string, CubismMotion>();
  private expressions = new Map<string, ACubismMotion>();
  private textures: WebGLTexture[] = [];
  private idleGroup: string | null = null;
  private shaderPath = '';
  ready = false;

  constructor(private readonly gl: WebGL2RenderingContext) {
    super();
  }

  /** Loads everything the model3.json names, then builds the renderer. */
  async load(modelURL: string, width: number, height: number, shaderPath: string): Promise<void> {
    this.home = modelURL.substring(0, modelURL.lastIndexOf('/') + 1);
    this.shaderPath = shaderPath;
    const settingBuffer = await fetchBuffer(modelURL);
    const setting = new CubismModelSettingJson(settingBuffer, settingBuffer.byteLength);
    this.setting = setting;

    const mocFile = setting.getModelFileName();
    if (!mocFile) throw new Error('model3.json 里没有 moc3 文件');
    const moc = await fetchBuffer(this.home + mocFile);
    this.loadModel(moc, true);
    if (!this._model) throw new Error('moc3 读取失败，可能和这个版本的 Cubism Core 不兼容');

    for (let i = 0; i < setting.getExpressionCount(); i++) {
      const name = setting.getExpressionName(i);
      const buffer = await fetchBuffer(this.home + setting.getExpressionFileName(i));
      const motion = this.loadExpression(buffer, buffer.byteLength, name);
      if (motion) this.expressions.set(name, motion);
    }
    if (this.expressions.size > 0) {
      this.scheduler.addUpdatableList(new CubismExpressionUpdater(this._expressionManager));
    }

    if (setting.getPhysicsFileName()) {
      const buffer = await fetchBuffer(this.home + setting.getPhysicsFileName());
      this.loadPhysics(buffer, buffer.byteLength);
      if (this._physics) this.scheduler.addUpdatableList(new CubismPhysicsUpdater(this._physics));
    }

    if (setting.getPoseFileName()) {
      const buffer = await fetchBuffer(this.home + setting.getPoseFileName());
      this.loadPose(buffer, buffer.byteLength);
      if (this._pose) this.scheduler.addUpdatableList(new CubismPoseUpdater(this._pose));
    }

    for (let i = 0; i < setting.getEyeBlinkParameterCount(); i++) {
      this.eyeBlinkIds.push(setting.getEyeBlinkParameterId(i));
    }
    if (this.eyeBlinkIds.length > 0) {
      this._eyeBlink = CubismEyeBlink.create(setting);
      this.scheduler.addUpdatableList(new CubismEyeBlinkUpdater(() => this.motionUpdated, this._eyeBlink));
    }

    const ids = CubismFramework.getIdManager();
    const angleX = ids.getId(CubismDefaultParameterId.ParamAngleX);
    const angleY = ids.getId(CubismDefaultParameterId.ParamAngleY);
    const angleZ = ids.getId(CubismDefaultParameterId.ParamAngleZ);
    const bodyX = ids.getId(CubismDefaultParameterId.ParamBodyAngleX);

    this._breath = CubismBreath.create();
    this._breath.setParameters([
      new BreathParameterData(angleX, 0.0, 15.0, 6.5345, 0.5),
      new BreathParameterData(angleY, 0.0, 8.0, 3.5345, 0.5),
      new BreathParameterData(angleZ, 0.0, 10.0, 5.5345, 0.5),
      new BreathParameterData(bodyX, 0.0, 4.0, 15.5345, 0.5),
      new BreathParameterData(ids.getId(CubismDefaultParameterId.ParamBreath), 0.5, 0.5, 3.2345, 1)
    ]);
    this.scheduler.addUpdatableList(new CubismBreathUpdater(this._breath));

    for (let i = 0; i < setting.getLipSyncParameterCount(); i++) {
      this.lipSyncIds.push(setting.getLipSyncParameterId(i));
    }
    if (this.lipSyncIds.length === 0) {
      // Many models leave the LipSync group empty; the standard mouth parameter still works.
      this.lipSyncIds.push(ids.getId(CubismDefaultParameterId.ParamMouthOpenY));
    }
    this.scheduler.addUpdatableList(new CubismLipSyncUpdater(this.lipSyncIds, this.mouth));

    this.look = CubismLook.create();
    this.look.setParameters([
      new LookParameterData(angleX, 30.0, 0.0, 0.0),
      new LookParameterData(angleY, 0.0, 30.0, 0.0),
      new LookParameterData(angleZ, 0.0, 0.0, -30.0),
      new LookParameterData(bodyX, 10.0, 0.0, 0.0),
      new LookParameterData(ids.getId(CubismDefaultParameterId.ParamEyeBallX), 1.0, 0.0, 0.0),
      new LookParameterData(ids.getId(CubismDefaultParameterId.ParamEyeBallY), 0.0, 1.0, 0.0)
    ]);
    this.scheduler.addUpdatableList(new CubismLookUpdater(this.look, this._dragManager));
    this.scheduler.sortUpdatableList();

    const layout = new Map<string, number>();
    setting.getLayoutMap(layout);
    this._modelMatrix.setupFromLayout(layout);

    this._model.saveParameters();
    for (let g = 0; g < setting.getMotionGroupCount(); g++) {
      const group = setting.getMotionGroupName(g);
      if (this.idleGroup === null && group.toLowerCase() === 'idle') this.idleGroup = group;
      for (let i = 0; i < setting.getMotionCount(group); i++) {
        const buffer = await fetchBuffer(this.home + setting.getMotionFileName(group, i));
        const motion = this.loadMotion(buffer, buffer.byteLength, `${group}_${i}`, undefined, undefined, setting, group, i, true);
        if (motion) {
          motion.setEffectIds(this.eyeBlinkIds, this.lipSyncIds);
          this.motions.set(`${group}_${i}`, motion);
        }
      }
    }
    this._motionManager.stopAllMotions();

    this.createRenderer(width, height);
    const renderer = this.getRenderer();
    renderer.setIsPremultipliedAlpha(true);
    for (let i = 0; i < setting.getTextureCount(); i++) {
      const file = setting.getTextureFileName(i);
      if (!file) continue;
      const texture = await this.loadTexture(this.home + file);
      this.textures.push(texture);
      renderer.bindTexture(i, texture);
    }
    renderer.startUp(this.gl);
    renderer.loadShaders(shaderPath);
    this.setRenderTargetSize(width, height);

    this._initialized = true;
    this.ready = true;
  }

  private loadTexture(url: string): Promise<WebGLTexture> {
    const gl = this.gl;
    return new Promise((resolve, reject) => {
      const image = new Image();
      image.onload = () => {
        const texture = gl.createTexture();
        if (!texture) return reject(new Error('无法创建贴图'));
        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, 1);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
        gl.generateMipmap(gl.TEXTURE_2D);
        gl.bindTexture(gl.TEXTURE_2D, null);
        resolve(texture);
      };
      image.onerror = () => reject(new Error(`贴图读取失败：${url}`));
      image.src = url;
    });
  }

  textureCount(): number {
    return this.textures.length;
  }

  info(): { expressions: string[]; motions: Record<string, number> } {
    const motions: Record<string, number> = {};
    const setting = this.setting;
    if (setting) {
      for (let g = 0; g < setting.getMotionGroupCount(); g++) {
        const group = setting.getMotionGroupName(g);
        motions[group] = setting.getMotionCount(group);
      }
    }
    return { expressions: [...this.expressions.keys()], motions };
  }

  update(deltaTimeSeconds: number): void {
    if (!this.ready) return;
    this._model.loadParameters();
    this.motionUpdated = false;
    if (this._motionManager.isFinished()) {
      this.startRandomIdle();
    } else {
      this.motionUpdated = this._motionManager.updateMotion(this._model, deltaTimeSeconds);
    }
    this._model.saveParameters();
    this.scheduler.onLateUpdate(this._model, deltaTimeSeconds);
    this._model.update();
  }

  draw(projection: CubismMatrix44, frameBuffer: WebGLFramebuffer | null, width: number, height: number): void {
    if (!this.ready) return;
    projection.multiplyByMatrix(this._modelMatrix);
    const renderer = this.getRenderer();
    renderer.setMvpMatrix(projection);
    renderer.setRenderState(frameBuffer, [0, 0, width, height]);
    renderer.drawModel(this.shaderPath);
  }

  /** True when the model is wider than tall in its own canvas units. */
  isWide(): boolean {
    return this._model ? this._model.getCanvasWidth() > 1.0 : false;
  }

  fitWidth(): void {
    this._modelMatrix.setWidth(2.0);
  }

  startMotion(group: string, index: number, priority = PriorityNormal): boolean {
    const motion = this.motions.get(`${group}_${index}`);
    if (!motion) return false;
    if (priority === PriorityForce) {
      this._motionManager.setReservePriority(priority);
    } else if (!this._motionManager.reserveMotion(priority)) {
      return false;
    }
    this._motionManager.startMotionPriority(motion, false, priority);
    return true;
  }

  private startRandomIdle(): void {
    const setting = this.setting;
    if (!setting || this.idleGroup === null) return;
    const count = setting.getMotionCount(this.idleGroup);
    if (count === 0) return;
    this.startMotion(this.idleGroup, Math.floor(Math.random() * count), PriorityIdle);
  }

  setExpression(name: string): boolean {
    const motion = this.expressions.get(name);
    if (!motion) return false;
    this._expressionManager.startMotion(motion, false);
    return true;
  }

  dispose(): void {
    for (const texture of this.textures) this.gl.deleteTexture(texture);
    this.textures = [];
    for (const motion of this.motions.values()) ACubismMotion.delete(motion);
    this.motions.clear();
    for (const motion of this.expressions.values()) ACubismMotion.delete(motion);
    this.expressions.clear();
    if (this.look) {
      CubismLook.delete(this.look);
      this.look = null;
    }
    this.scheduler.release();
    this.ready = false;
    this.release();
  }
}

// MARK: - Stage

class Stage {
  private readonly canvas: HTMLCanvasElement;
  private readonly gl: WebGL2RenderingContext;
  private readonly frameBuffer: WebGLFramebuffer | null;
  private readonly shaderPath = new URL('shaders/', location.href).href;
  private model: CompanionModel | null = null;
  private lastTime = performance.now();
  private frames = 0;
  private fpsSince = performance.now();
  private zoom = 1.0;
  private offsetY = 0.0;
  private loadToken = 0;

  constructor(canvas: HTMLCanvasElement) {
    this.canvas = canvas;
    const gl = canvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true, antialias: true });
    if (!gl) throw new Error('这个网页视图不支持 WebGL 2');
    this.gl = gl;
    this.frameBuffer = gl.getParameter(gl.FRAMEBUFFER_BINDING);
    this.resize();
    new ResizeObserver(() => this.resize()).observe(canvas);
    canvas.addEventListener('wheel', event => {
      event.preventDefault();
      this.zoom = Math.min(4, Math.max(0.5, this.zoom * Math.exp(-event.deltaY * 0.002)));
    }, { passive: false });
    let dragStart: number | null = null;
    let offsetStart = 0;
    canvas.addEventListener('pointerdown', event => {
      dragStart = event.clientY;
      offsetStart = this.offsetY;
      canvas.setPointerCapture(event.pointerId);
    });
    canvas.addEventListener('pointermove', event => {
      if (dragStart === null) return;
      this.offsetY = offsetStart - ((event.clientY - dragStart) / canvas.clientHeight) * 2;
    });
    canvas.addEventListener('pointerup', () => { dragStart = null; });
    requestAnimationFrame(time => this.frame(time));
  }

  private resize(): void {
    const ratio = window.devicePixelRatio || 1;
    this.canvas.width = Math.max(1, Math.round(this.canvas.clientWidth * ratio));
    this.canvas.height = Math.max(1, Math.round(this.canvas.clientHeight * ratio));
    this.gl.viewport(0, 0, this.canvas.width, this.canvas.height);
    this.model?.setRenderTargetSize(this.canvas.width, this.canvas.height);
  }

  async load(modelURL: string): Promise<void> {
    const token = ++this.loadToken;
    const started = performance.now();
    this.model?.dispose();
    this.model = null;
    const model = new CompanionModel(this.gl);
    try {
      await model.load(modelURL, this.canvas.width, this.canvas.height, this.shaderPath);
    } catch (error) {
      model.dispose();
      throw error;
    }
    if (token !== this.loadToken) {
      model.dispose();
      return;
    }
    this.model = model;
    this.zoom = 1.0;
    this.offsetY = 0.0;
    const info = model.info();
    const name = decodeURIComponent(modelURL.split('/').slice(-2, -1)[0] ?? modelURL);
    post({
      type: 'loaded',
      model: name,
      expressions: info.expressions,
      motions: info.motions,
      loadMs: Math.round(performance.now() - started),
      textures: model.textureCount()
    });
  }

  current(): CompanionModel | null {
    return this.model;
  }

  setFrame(zoom: number, offsetY: number): void {
    this.zoom = zoom;
    this.offsetY = offsetY;
  }

  private frame(time: number): void {
    requestAnimationFrame(next => this.frame(next));
    const delta = Math.min(0.1, (time - this.lastTime) / 1000);
    this.lastTime = time;

    const gl = this.gl;
    if (gl.isContextLost()) return;
    gl.clearColor(0, 0, 0, 0);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.clearDepth(1.0);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);

    const model = this.model;
    if (model && model.ready) {
      const offscreen = CubismWebGLOffscreenManager.getInstance();
      offscreen.beginFrameProcess(gl);
      const { width, height } = this.canvas;
      const projection = new CubismMatrix44();
      if (model.isWide() && width < height) {
        model.fitWidth();
        projection.scale(1.0, width / height);
      } else {
        projection.scale(height / width, 1.0);
      }
      const view = new CubismMatrix44();
      view.scale(this.zoom, this.zoom);
      view.translate(0, this.offsetY);
      projection.multiplyByMatrix(view);
      model.update(delta);
      model.draw(projection, this.frameBuffer, width, height);
      offscreen.endFrameProcess(gl);
      offscreen.releaseStaleRenderTextures(gl);
    }

    this.frames++;
    if (time - this.fpsSince >= 1000) {
      post({ type: 'fps', value: Math.round((this.frames * 1000) / (time - this.fpsSince)) });
      this.frames = 0;
      this.fpsSince = time;
    }
  }
}

// MARK: - Start

function start(): void {
  const option = new Option();
  option.logFunction = (message: string) => post({ type: 'log', message });
  option.loggingLevel = LogLevel.LogLevel_Warning;
  if (!CubismFramework.startUp(option)) {
    post({ type: 'error', message: 'Cubism 框架启动失败，检查 live2dcubismcore.min.js 是否装好' });
    return;
  }
  CubismFramework.initialize();

  const canvas = document.getElementById('stage') as HTMLCanvasElement;
  let stage: Stage;
  try {
    stage = new Stage(canvas);
  } catch (error) {
    post({ type: 'error', message: String((error as Error).message ?? error) });
    return;
  }

  const api = {
    load(modelURL: string): void {
      stage.load(modelURL).catch(error => post({ type: 'error', message: String(error?.message ?? error) }));
    },
    /** x and y in -1…1, y up; 0,0 looks straight ahead. */
    look(x: number, y: number): void {
      stage.current()?.setDragging(x, y);
    },
    /** 0…1 playback level from Swift. */
    mouth(level: number): void {
      const model = stage.current();
      if (model) model.mouth.target = Math.max(0, Math.min(1, level));
    },
    expression(name: string): boolean {
      return stage.current()?.setExpression(name) ?? false;
    },
    motion(group: string, index: number): boolean {
      return stage.current()?.startMotion(group, index, PriorityForce) ?? false;
    },
    frame(zoom: number, offsetY: number): void {
      stage.setFrame(zoom, offsetY);
    }
  };
  (window as any).ddr = api;
  post({ type: 'ready' });
}

if (typeof (window as any).Live2DCubismCore === 'undefined') {
  post({ type: 'error', message: '没有找到 Cubism Core（live2dcubismcore.min.js），请先运行 Scripts/setup-live2d.sh' });
} else {
  start();
}
