// Pocket's bridge to the converter. The page runs off-screen inside the app,
// so it has no UI: the app calls window.pocketConvert and awaits the result.
import { effect } from "@preact/signals";
import { ConversionOptions } from "./main";
import { LoadingToolsText } from "./ui/AppState";

type Option = [any, any]; // [format, handler]

let options: Option[] = [];

const post = (message: unknown) => (window as any).webkit?.messageHandlers?.pocket?.postMessage(message);

const extensionOf = (name: string) => name.split(".").pop()?.toLowerCase() ?? "";

// Once every handler has loaded, report the output formats to the app.
effect(() => {
  if (LoadingToolsText.value !== undefined) return;
  options = [...ConversionOptions] as Option[];
  const formats = new Set(options.filter(([format]) => format.to).map(([format]) => format.extension.toLowerCase()));
  post({ formats: [...formats].sort() });
});

/**
 * Converts one file. The input is fetched from the app (`inputURL`) and every
 * output is POSTed back to pocket://app/output/<name> as raw bytes.
 * Resolves to the output file names; rejects with a readable message.
 */
(window as any).pocketConvert = async (inputURL: string, name: string, extension: string) => {
  const from = options.find(([format]) => format.from && format.extension.toLowerCase() === extensionOf(name));
  if (!from) throw new Error(`Pocket can’t read .${extensionOf(name)} files.`);
  const to = options.find(([format]) => format.to && format.extension.toLowerCase() === extension.toLowerCase());
  if (!to) throw new Error(`Pocket can’t write .${extension} files.`);

  const response = await fetch(inputURL);
  if (!response.ok) throw new Error("Couldn’t read the input file.");
  const bytes = new Uint8Array(await response.arrayBuffer());

  const result = await (window as any).tryConvertByTraversing(
    [{ name, bytes }],
    { format: from[0], handler: from[1] },
    { format: to[0], handler: to[1] },
    new AbortController().signal,
  );
  if (!result) throw new Error(`No conversion path from .${extensionOf(name)} to .${extension}.`);

  const saved: string[] = [];
  for (const output of result.files) {
    const upload = await fetch("pocket://app/output/" + encodeURIComponent(output.name), {
      method: "POST",
      body: output.bytes,
    });
    if (!upload.ok) throw new Error(await upload.text());
    saved.push(output.name);
  }
  return saved;
};
