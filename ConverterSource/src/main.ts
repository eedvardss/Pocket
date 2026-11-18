import {
  type FileFormat,
  type FileData,
  type FormatHandler,
  type ConvertPathNode,
  stripFormat,
  stripHandler,
  stripPathNode,
} from "./FormatHandler.js";
import handlers from "./handlers/index.js";
import * as comlink from "comlink";
import type { TraversionGraph } from "./TraversionGraph.js";
import TraversionGraphWorker from "./TraversionGraph.js?worker";
import { CurrentPage, LoadingToolsText, Pages } from "./ui/AppState.js";
import { signal } from "@preact/signals";
import { Mode, ModeEnum } from "./ui/ModeStore.js";
import { ProgressStore } from "./ui/ProgressStore.js";

type FileRecord = Record<`${string}-${string}`, File>;

export type ConversionOptionsMap = Map<FileFormat, FormatHandler>;
export type ConversionOption = ConversionOptionsMap extends Map<infer K, infer V> ? [K, V] : never;

export const ConversionOptions: ConversionOptionsMap = new Map();

export const SelectedFiles = signal<FileRecord>({});

export function goToUploadHome(): void {
  CurrentPage.value = Pages.Upload;
  SelectedFiles.value = {};
}

export const ConversionsFromAnyInput: ConvertPathNode[] = handlers
  .filter((h) => h.supportAnyInput && h.supportedFormats)
  .flatMap((h) => h.supportedFormats!.filter((f) => f.to).map((f) => ({ handler: h, format: f })));

window.supportedFormatCache = new Map();
window.traversionGraph = comlink.wrap<TraversionGraph>(new TraversionGraphWorker());

window.printSupportedFormatCache = () => {
  const entries = [];
  for (const entry of window.supportedFormatCache) entries.push(entry);
  return JSON.stringify(entries, null, 2);
};

async function buildOptionList() {
  ConversionOptions.clear();

  for (const handler of handlers) {
    if (!window.supportedFormatCache.has(handler.name)) {
      console.warn(`Cache miss for formats of handler "${handler.name}"`);

      try {
        await handler.init();
      } catch (error) {
        console.error(`Error while initializing ${handler.name}:`, error);
        continue;
      }

      if (handler.supportedFormats) {
        window.supportedFormatCache.set(handler.name, handler.supportedFormats);
        console.info(`Updated supported format cache for "${handler.name}"`);
      }
    }

    const supportedFormats = window.supportedFormatCache.get(handler.name);

    if (!supportedFormats) {
      console.warn(`Handler "${handler.name}" doesn't support any formats`);
      continue;
    }

    for (const format of supportedFormats) {
      if (!format.mime) continue;
      ConversionOptions.set(format, handler);
    }
  }

  await window.traversionGraph.init(
    new Map(
      [...window.supportedFormatCache].map(([key, value]) => [
        key,
        value.map((format) => stripFormat(format)),
      ]),
    ),
    handlers.map((handler) => stripHandler(handler)),
  );
  LoadingToolsText.value = undefined;
}

let deadEndAttempts: ConvertPathNode[][];

async function attemptConvertPath(files: FileData[], path: ConvertPathNode[], abort?: AbortSignal) {
  const pathString = path.map((c) => c.format.format).join(" → ");

  for (const deadEnd of deadEndAttempts) {
    let isDeadEnd = true;
    for (let i = 0; i < deadEnd.length; i++) {
      if (path[i] === deadEnd[i]) continue;
      isDeadEnd = false;
      break;
    }
    if (isDeadEnd) {
      const deadEndString = deadEnd
        .slice(-2)
        .map((c) => c.format.format)
        .join(" → ");
      console.warn(`Skipping ${pathString} due to dead end near ${deadEndString}.`);
      return null;
    }
  }

  ProgressStore.progress(`Trying ${pathString}...`, 0);

  const totalSteps = path.length - 1;
  for (let i = 0; i < path.length - 1; i++) {
    if (abort?.aborted) return null;

    const handlerDef = path[i + 1].handler;
    const handler = handlers.find((handler) => handler.name == handlerDef.name);
    if (!handler) throw `Handler "${handlerDef.name}" not found, even though the path contains it.`;
    const ctx = ProgressStore.createContext(handler.name, abort);

    try {
      let supportedFormats = window.supportedFormatCache.get(handler.name);

      if (!handler.ready) {
        ctx.log(`Initializing ${handler.name}...`);
        await handler.init();
        if (!handler.ready) throw `Handler "${handler.name}" not ready after init.`;
        if (handler.supportedFormats) {
          window.supportedFormatCache.set(handler.name, handler.supportedFormats);
          supportedFormats = handler.supportedFormats;
        }
      }

      if (!supportedFormats) throw `Handler "${handler.name}" doesn't support any formats.`;

      const inputFormat =
        supportedFormats.find(
          (c) => c.from && c.mime === path[i].format.mime && c.format === path[i].format.format,
        ) || (handler.supportAnyInput ? path[i].format : undefined);

      if (!inputFormat)
        throw `Handler "${handler.name}" doesn't support the "${path[i].format.format}" format.`;

      ctx.log(`Converting ${path[i].format.format} → ${path[i + 1].format.format}`);
      ProgressStore.progress(
        `${handler.name}: ${path[i].format.format} → ${path[i + 1].format.format}`,
        i / totalSteps,
      );

      files = (
        await Promise.all([
          handler.doConvert(files, inputFormat, path[i + 1].format, undefined, ctx),
          new Promise((resolve) => setTimeout(resolve, 0)),
        ])
      )[0];

      ctx.log(`Step ${i + 1}/${totalSteps} complete`);
      if (files.some((c) => !c.bytes.length)) throw "Output is empty.";
    } catch (e) {
      if (e instanceof DOMException && e.name === "AbortError") {
        throw e;
      }

      console.log(path.map((c) => c.format.format));
      console.error(handler.name, `${path[i].format.format} → ${path[i + 1].format.format}`, e);

      const deadEndPath = path.slice(0, i + 2);
      deadEndAttempts.push(deadEndPath);
      await window.traversionGraph.addDeadEndPath(path.slice(0, i + 2));

      ctx.log(`Dead end: ${path[i].format.format} → ${path[i + 1].format.format}`);
      ProgressStore.progress("Looking for a valid path...", 0);
      await new Promise((resolve) => setTimeout(resolve, 0));

      return null;
    }
  }

  return { files, path };
}

window.tryConvertByTraversing = async function (
  files: FileData[],
  from: ConvertPathNode,
  to: ConvertPathNode,
  abort?: AbortSignal,
) {
  deadEndAttempts = [];
  await window.traversionGraph.clearDeadEndPaths();
  const paths = await window.traversionGraph.searchPathProxied(
    stripPathNode(from),
    stripPathNode(to),
    Mode.value === ModeEnum.Simple,
  );
  while (true) {
    const { value: path, done } = await paths.next();
    if (done) return null;
    if (abort?.aborted) return null;
    if (path.at(-1)?.handler === to.handler) {
      path[path.length - 1] = to;
    }
    const attempt = await attemptConvertPath(files, path, abort);
    if (attempt) return attempt;
  }
};

async function initSupportedFormats() {
  try {
    try {
      const cacheJSON = await fetch("cache.json").then((r) => r.json());
      window.supportedFormatCache = new Map(cacheJSON);
    } catch {
      console.warn(
        "Missing supported format precache.\n\n" +
          "Consider saving the output of printSupportedFormatCache() to cache.json.",
      );
    }
    await buildOptionList();
    console.log("Built initial format list.");
  } catch (e) {
    console.error(e);
    LoadingToolsText.value = "Could not load formats.";
  }
}

void initSupportedFormats();

console.debug(ConversionOptions);
