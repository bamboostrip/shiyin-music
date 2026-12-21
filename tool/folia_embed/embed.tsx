import React, { useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { createRoot } from 'react-dom/client';
import { MotionValue, useMotionValue } from 'framer-motion';
import '../src/index.css';
import '../src/i18n/config';
import VisualizerRenderer from '../src/components/visualizer/VisualizerRenderer';
import { LyricRenderQualityGlobalContext } from '../src/components/visualizer/renderQuality/lyricRenderQualityPin';
import { VISUALIZER_REGISTRY } from '../src/components/visualizer/registry';
import type { VisualizerTuningBundle } from '../src/components/visualizer/tuningRegistry';
import { findLatestActiveLineIndex } from '../src/utils/appPlaybackHelpers';
import { buildBuiltinDualTheme } from '../src/hooks/themeControllerState';
import { buildVisualizerTheme } from '../src/components/app/presentation/buildVisualizerTheme';
import type { Line, LyricRenderQuality, Theme, VisualizerMode, Word } from '../src/types';

// Minimal host bridge: the app under test (Folia's registry/renderer) is untouched;
// this entry only feeds it a clock, parsed lines, a theme and a mode.

export interface BridgePayload {
    mode?: string;
    lines?: Line[];
    positionSec?: number;
    playing?: boolean;
    durationSec?: number;
    theme?: Partial<Theme> | null;
    seed?: string | number;
    songTitle?: string | null;
    songArtist?: string | null;
    songAlbum?: string | null;
    coverUrl?: string | null;
    lyricsFontScale?: number;
    subtitleFontScale?: number;
    showTranslation?: boolean;
    showRomanization?: boolean;
    visualizerTunings?: VisualizerTuningBundle;
    lyricRenderQuality?: LyricRenderQuality | null;
}

export interface BridgeClock {
    positionSec: number;
    anchoredAtMs: number;
    playing: boolean;
    durationSec: number;
}

export class BridgeStore {
    private snapshot: BridgePayload = {};
    private listeners = new Set<() => void>();
    clock: BridgeClock = { positionSec: 0, anchoredAtMs: Date.now(), playing: false, durationSec: 0 };

    subscribe = (listener: () => void) => {
        this.listeners.add(listener);
        return () => {
            this.listeners.delete(listener);
        };
    };

    getSnapshot = () => this.snapshot;

    receive(payload: BridgePayload) {
        const previous = this.snapshot;
        const { positionSec, playing, durationSec, ...rest } = payload;
        if (positionSec !== undefined || playing !== undefined || durationSec !== undefined) {
            this.clock = {
                positionSec: Number(positionSec ?? this.clock.positionSec) || 0,
                anchoredAtMs: Date.now(),
                playing: playing ?? this.clock.playing,
                durationSec: Number(durationSec ?? this.clock.durationSec) || 0,
            };
        }
        const previousDuration = previous.durationSec;
        const keysChanged = Object.keys(rest).some(key => (previous as Record<string, unknown>)[key] !== (rest as Record<string, unknown>)[key]);
        const durationChanged = durationSec !== undefined && durationSec !== previousDuration;
        if (!keysChanged && !durationChanged) return;
        this.snapshot = { ...previous, ...payload };
        this.listeners.forEach(listener => listener());
    }

    notify() {
        this.snapshot = { ...this.snapshot };
        this.listeners.forEach(listener => listener());
    }

    now(nowMs = Date.now()) {
        const clock = this.clock;
        if (!clock.playing) return clock.positionSec;
        const elapsed = Math.max(0, nowMs - clock.anchoredAtMs) / 1000;
        const value = clock.positionSec + elapsed;
        return clock.durationSec > 0 ? Math.min(value, clock.durationSec) : value;
    }
}

export const bridgeStore = new BridgeStore();

const DEFAULTS: Theme = {
    name: 'Shiyin',
    backgroundColor: '#0c0d18',
    primaryColor: '#f7f3ff',
    accentColor: '#ff7eb6',
    secondaryColor: '#7cc7ff',
    fontStyle: 'sans',
    animationIntensity: 'normal',
};

const hashSeed = (seed: string) => {
    let hash = 2166136261;
    for (let index = 0; index < seed.length; index += 1) {
        hash ^= seed.charCodeAt(index);
        hash = Math.imul(hash, 16777619);
    }
    return hash >>> 0;
};

const seededRandom = (seed: string) => {
    let state = hashSeed(seed) || 1;
    return () => {
        state += 0x6d2b79f5;
        let t = state;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
};

const resolveTheme = (payload: BridgePayload): Theme => {
    const custom = payload.theme;
    if (custom && custom.backgroundColor && custom.primaryColor) {
        return { ...DEFAULTS, ...custom } as Theme;
    }
    const seed = String(payload.seed ?? 'shiyin-folia');
    const builtin = buildBuiltinDualTheme({ random: seededRandom(seed) });
    return { ...builtin.dark, ...(custom ?? {}) } as Theme;
};

const isHexColor = (value: unknown): value is string =>
    typeof value === 'string' && /^#(?:[0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(value.trim());

const sanitizeLine = (raw: Line): Line => {
    const words: Word[] = (raw.words ?? []).map(word => ({
        text: String(word.text ?? ''),
        startTime: Number(word.startTime) || 0,
        endTime: Number(word.endTime) || Number(word.startTime) || 0,
    }));
    return {
        words,
        startTime: Number(raw.startTime) || 0,
        endTime: Number(raw.endTime) || Number(raw.startTime) || 0,
        fullText: String(raw.fullText ?? ''),
        translation: raw.translation,
        romanization: raw.romanization,
        backgroundVocals: raw.backgroundVocals,
        isChorus: raw.isChorus,
        songPart: raw.songPart,
        renderHints: raw.renderHints,
    };
};

const postToHost = (message: object) => {
    try {
        window.FoliaBridge?.postMessage(JSON.stringify(message));
    } catch {
        // Host channel is optional in a plain browser preview.
    }
};

const FoliaEmbedView: React.FC = () => {
    const payload = useSyncExternalStore(bridgeStore.subscribe, bridgeStore.getSnapshot);
    const currentTime = useMotionValue(0);
    const audioPower = useMotionValue(0);
    const bass = useMotionValue(0);
    const lowMid = useMotionValue(0);
    const mid = useMotionValue(0);
    const vocal = useMotionValue(0);
    const treble = useMotionValue(0);
    const emptySpectrum = useMemo(() => new Uint8Array(0), []);
    const spectrum = useMotionValue(emptySpectrum);
    const audioBands = useMemo(
        () => ({ bass, lowMid, mid, vocal, treble, spectrum }),
        [bass, mid, lowMid, spectrum, treble, vocal],
    );
    const [currentLineIndex, setCurrentLineIndex] = useState(-1);
    const [, setViewportVersion] = useState(0);
    useEffect(() => {
        const onResize = () => setViewportVersion(version => version + 1);
        window.addEventListener('resize', onResize);
        return () => window.removeEventListener('resize', onResize);
    }, []);
    const lineIndexRef = useRef(-1);

    const lines = useMemo(() => (payload.lines ?? []).map(sanitizeLine), [payload.lines]);
    const linesRef = useRef<Line[]>(lines);
    linesRef.current = lines;

    useEffect(() => {
        let frameId = 0;
        const tick = () => {
            const time = bridgeStore.now();
            currentTime.set(time);
            const nextLines = linesRef.current;
            const nextIndex = nextLines.length > 0 ? findLatestActiveLineIndex(nextLines, time) : -1;
            if (nextIndex !== lineIndexRef.current) {
                lineIndexRef.current = nextIndex;
                setCurrentLineIndex(nextIndex);
            }
            frameId = window.requestAnimationFrame(tick);
        };
        frameId = window.requestAnimationFrame(tick);
        return () => window.cancelAnimationFrame(frameId);
    }, [currentTime]);

    const theme = useMemo(
        () => resolveTheme(payload),
        [payload.theme, payload.seed],
    );

    const seed = String(payload.seed ?? 'shiyin-folia');
    const mode = (payload.mode || 'classic') as VisualizerMode;

    const { visualizerTheme, visualizerSubtitleTheme } = useMemo(() => buildVisualizerTheme({
        appStyle: {},
        theme,
        lyricsFontStyle: theme.fontStyle ?? 'sans',
        lyricsFontWeight: theme.fontWeight ?? null,
        lyricsCustomFontFamily: theme.fontFamily ?? null,
        lyricsFontFallbackFamilies: theme.fontFamilyStack,
        subtitleFontInheritsLyrics: true,
        visualizerMode: mode,
    }), [theme, mode]);

    const showTranslation = payload.showTranslation ?? true;
    const showRomanization = payload.showRomanization ?? false;
    const subtitleContentMode = showRomanization
        ? (showTranslation ? 'both' : 'romanization')
        : (showTranslation ? 'translation' : 'none');

    const handleSeek = (seconds: number) => {
        if (!Number.isFinite(seconds)) return;
        postToHost({ type: 'seek', timeSec: Math.max(0, seconds) });
    };

    const background = isHexColor(theme.backgroundColor) ? theme.backgroundColor : '#0c0d18';

    // The host pushes the real document right after 'ready'; until then show a
    // plain dark stage instead of flash-mounting the default classic scene.
    if (!payload.mode) {
        return (
            <div
                style={{
                    position: 'absolute',
                    left: 0,
                    top: 0,
                    width: window.innerWidth,
                    height: window.innerHeight,
                    backgroundColor: '#07070D',
                }}
            />
        );
    }

    return (
        <div
            className="overflow-hidden"
            style={{
                position: 'absolute',
                left: 0,
                top: 0,
                width: window.innerWidth,
                height: window.innerHeight,
                backgroundColor: background,
                color: theme.primaryColor,
            }}
        >
            <LyricRenderQualityGlobalContext.Provider value={payload.lyricRenderQuality ?? null}>
                <VisualizerRenderer
                    mode={mode}
                    animateStyleSwitch={false}
                    visualizerTunings={payload.visualizerTunings}
                    currentTime={currentTime}
                    duration={payload.durationSec ?? 0}
                    currentLineIndex={currentLineIndex}
                    lines={lines}
                    theme={visualizerTheme}
                    subtitleTheme={visualizerSubtitleTheme}
                    isDaylight={false}
                    audioPower={audioPower}
                    audioBands={audioBands}
                    songTitle={payload.songTitle ?? ''}
                    songArtist={payload.songArtist ?? ''}
                    songAlbum={payload.songAlbum ?? ''}
                    coverUrl={payload.coverUrl ?? null}
                    showText={true}
                    seed={seed}
                    paused={!payload.playing}
                    staticMode={false}
                    visualizerOpacity={1}
                    lyricsFontScale={payload.lyricsFontScale ?? 1}
                    subtitleFontScale={payload.subtitleFontScale ?? 1}
                    subtitleOverlayBackground={false}
                    subtitleUpcomingLyricsBlur={false}
                    subtitleOverlayOpacity={1}
                    showSubtitleTranslation={showTranslation}
                    hideTranslationSubtitle={!showTranslation}
                    subtitleContentMode={subtitleContentMode}
                    isPlayerChromeHidden={true}
                    onLyricLineSeek={handleSeek}
                />
            </LyricRenderQualityGlobalContext.Provider>
        </div>
    );
};

// ---------------------------------------------------------------------------
// Browser demo fixture (also used for screenshots): ?demo=1&mode=<id>&t=<sec>
// ---------------------------------------------------------------------------

const demoWordTimings: Array<[number, number, string, string, string]> = [
    [1.2, 5.6, '夜色把城市的灯 一盏一盏点亮', 'Night lights the city, one lamp at a time.', '夜色把城市的灯，一盏一盏点亮'],
    [6.4, 10.8, '晚风沿着海岸 写下透明的诗', 'The evening wind writes a clear poem along the shore.', '晚风沿着海岸，写下透明的诗'],
    [11.6, 16.8, 'We are drifting through the neon rain', '我们穿过霓虹色的雨', 'We are drifting through the neon rain'],
    [17.6, 22.6, '把没说完的话 交给星光', 'Give the unsaid words to the starlight.', '把没说完的话，交给星光'],
    [23.4, 28.6, '让这一刻慢下来 再慢一些', 'Let this moment slow down, a little slower still.', '让这一刻慢下来，再慢一些'],
    [29.4, 35.0, '我们在歌声里 找到回家的方向', 'In this song we find our way home.', '我们在歌声里，找到回家的方向'],
];

const buildDemoLines = (): Line[] => demoWordTimings.map(([start, end, text, translation, romanization]) => {
    const chars = Array.from(text);
    const span = (end - start) / Math.max(chars.length, 1);
    const words: Word[] = chars.map((char, index) => ({
        text: char,
        startTime: start + index * span,
        endTime: start + (index + 1) * span,
    }));
    return {
        words,
        startTime: start,
        endTime: end,
        fullText: text,
        translation,
        romanization,
    };
});

const installGlobalApi = () => {
    window.FoliaEmbed = {
        receive: (payload: BridgePayload | string) => {
            const parsed = typeof payload === 'string' ? JSON.parse(payload) : payload;
            bridgeStore.receive(parsed);
            return true;
        },
        listModes: () => VISUALIZER_REGISTRY.map(entry => ({ mode: entry.mode, label: entry.labelFallback })),
        store: bridgeStore,
    };
};

// The upstream visualizers are laid out for a wide stage (OBS/desktop). On a
// phone-sized viewport we lay out on a 1080px-wide logical portrait stage and
// zoom the whole stage down to the physical width, so canvases stay sharp and
// typography keeps the proportions the styles were designed for.
const installPhoneViewport = () => {
    const realDpr = window.devicePixelRatio || 1;
    let logicalWidth = window.innerWidth;
    let logicalHeight = window.innerHeight;
    let zoom = 1;
    let viewportDpr = realDpr;

    const apply = () => {
        const root = document.documentElement;
        const realWidth = root.clientWidth || window.innerWidth;
        const realHeight = root.clientHeight || window.innerHeight;
        const portraitPhone = realWidth < 720 && realHeight > realWidth;
        if (portraitPhone) {
            zoom = realWidth / 1080;
            logicalWidth = 1080;
            logicalHeight = realHeight / zoom;
            viewportDpr = Math.max(1, realDpr * zoom);
        } else {
            zoom = 1;
            logicalWidth = realWidth;
            logicalHeight = realHeight;
            viewportDpr = realDpr;
        }
        document.body.style.margin = '0';
        document.body.style.overflow = 'hidden';
        const rootElement = document.getElementById('root');
        if (rootElement) {
            rootElement.style.zoom = String(zoom);
            rootElement.style.width = `${logicalWidth}px`;
            rootElement.style.height = `${logicalHeight}px`;
            rootElement.style.overflow = 'hidden';
        }
    };

    try {
        Object.defineProperty(window, 'innerWidth', { configurable: true, get: () => logicalWidth });
        Object.defineProperty(window, 'innerHeight', { configurable: true, get: () => logicalHeight });
        Object.defineProperty(window, 'devicePixelRatio', { configurable: true, get: () => viewportDpr });
        Object.defineProperty(window, 'outerWidth', { configurable: true, get: () => logicalWidth });
        Object.defineProperty(window, 'outerHeight', { configurable: true, get: () => logicalHeight });
    } catch {
        // A browser refusing the override still gets the unscaled stage.
    }

    apply();
    window.addEventListener('resize', () => {
        apply();
        window.dispatchEvent(new Event('resize'));
    });
};

const bootstrap = () => {
    installPhoneViewport();
    installGlobalApi();
    const rootElement = document.getElementById('root');
    if (!rootElement) throw new Error('Folia Embed: #root missing');
    const root = createRoot(rootElement);

    const params = new URLSearchParams(window.location.search);
    const isDemo = params.get('demo') === '1';
    if (isDemo) {
        const lines = buildDemoLines();
        const mode = params.get('mode') || 'classic';
        const durationSec = 38;
        const startSec = Number(params.get('t')) || 0;
        const paused = params.get('paused') === '1';
        bridgeStore.receive({ mode, lines, positionSec: startSec, playing: !paused, durationSec, seed: params.get('seed') ?? 'shiyin-demo' });
        if (!paused) {
            document.addEventListener('visibilitychange', () => {
                if (document.hidden) return;
                const elapsed = startSec + (Date.now() - bridgeStore.clock.anchoredAtMs) / 1000;
                bridgeStore.receive({ positionSec: Math.min(elapsed, durationSec), playing: true, durationSec });
            });
        }
    }

    root.render(
        <React.StrictMode>
            <FoliaEmbedView />
        </React.StrictMode>,
    );

    postToHost({ type: 'ready', modes: VISUALIZER_REGISTRY.map(entry => entry.mode) });
};

declare global {
    interface Window {
        FoliaEmbed?: {
            receive: (payload: BridgePayload | string) => boolean;
            listModes: () => Array<{ mode: string; label: string }>;
            store: BridgeStore;
        };
        FoliaBridge?: { postMessage: (message: string) => void };
    }
}

bootstrap();
