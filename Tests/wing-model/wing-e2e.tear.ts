import { assert, choice, expect, host, test, type Choice } from "@anomaly/tear/mbt";
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import * as path from "node:path";
import * as readline from "node:readline";

interface HostSnap {
  ok: boolean;
  tcp_port: number;
  udp_port: number;
  state: string;
  active_monitor: string;
  client_connected: boolean;
  client_udp_seen: boolean;
  last_theme: string | null;
  last_clipboard: string | null;
  received_leaves: number;
  received_panes: number;
  pairing_uri: string | null;
}

interface ClientSnap {
  ok: boolean;
  connected: boolean;
  state: string;
  active_monitor: string;
  cursor_visible: boolean;
  cursor_x: number;
  cursor_y: number;
  held_buttons: number;
  held_keys: number;
  theme_slug: string | null;
  clipboard_text: string | null;
  received_panes: string[];
  received_pty_bytes: number;
  pongs_received: number;
}

interface SystemSnap {
  host: HostSnap;
  client: ClientSnap;
}

class JsonLineProc {
  private proc: ChildProcessWithoutNullStreams;
  private rl: readline.Interface;
  private queue: ((line: string) => void)[] = [];
  private buffer: string[] = [];

  constructor(binPath: string, args: string[] = []) {
    this.proc = spawn(binPath, args, { stdio: ["pipe", "pipe", "pipe"] });
    this.rl = readline.createInterface({ input: this.proc.stdout });
    this.rl.on("line", (line) => {
      const waiter = this.queue.shift();
      if (waiter) waiter(line);
      else this.buffer.push(line);
    });
  }

  async nextLine(): Promise<string> {
    if (this.buffer.length > 0) return this.buffer.shift()!;
    return new Promise((resolve) => this.queue.push(resolve));
  }

  async send<T>(cmd: Record<string, unknown>): Promise<T> {
    this.proc.stdin.write(JSON.stringify(cmd) + "\n");
    const line = await this.nextLine();
    return JSON.parse(line) as T;
  }

  async close(): Promise<void> {
    try {
      this.proc.stdin.write(JSON.stringify({ op: "quit" }) + "\n");
    } catch {
      // ignore
    }
    this.rl.close();
    this.proc.kill("SIGTERM");
  }
}

class WingTwoProcessHarness {
  hostProc: JsonLineProc;
  clientProc: JsonLineProc;
  lastHost!: HostSnap;
  lastClient!: ClientSnap;
  paneSeq = 0;

  constructor(hostBin: string, clientBin: string) {
    this.hostProc = new JsonLineProc(hostBin, ["--tcp-port", "0", "--udp-port", "0"]);
    this.clientProc = new JsonLineProc(clientBin);
  }

  async init(): Promise<void> {
    this.lastHost = JSON.parse(await this.hostProc.nextLine()) as HostSnap;
    this.lastClient = JSON.parse(await this.clientProc.nextLine()) as ClientSnap;
  }

  async settle(): Promise<void> {
    await new Promise((r) => setTimeout(r, 18));
    this.lastHost = await this.hostProc.send<HostSnap>({ op: "status" });
    this.lastClient = await this.clientProc.send<ClientSnap>({ op: "status" });
  }

  async close(): Promise<void> {
    await this.clientProc.close();
    await this.hostProc.close();
  }
}

type Act =
  | { op: "pair" }
  | { op: "theme_sync"; slug: string }
  | { op: "enter_wing" }
  | { op: "pointer_move"; dx: number; dy: number }
  | { op: "click" }
  | { op: "key_tap"; keycode: number }
  | { op: "throw_web" }
  | { op: "throw_pty" }
  | { op: "clipboard"; text: string }
  | { op: "panic_escape" }
  | { op: "watchdog_timeout" }
  | { op: "disconnect" };

interface RefState {
  expectedTheme: string | null;
  expectedPanes: string[];
  expectedClipboard: string | null;
  minPtyBytes: number;
  escapedOrDisconnected: boolean;
}

const repoRoot = path.resolve(import.meta.dir, "../..");
const hostBin = path.join(repoRoot, "shared/opad-core/target/release/wing-host-sim");
const clientBin = path.join(repoRoot, "shared/opad-core/target/release/wing-client-sim");

const wingPair = host<WingTwoProcessHarness, Act, SystemSnap, SystemSnap>({
  async open() {
    const h = new WingTwoProcessHarness(hostBin, clientBin);
    await h.init();
    return h;
  },
  async act(app, a) {
    switch (a.op) {
      case "pair": {
        const hostSnap = await app.hostProc.send<HostSnap>({
          op: "pair_uri",
          secret: "tear-live-loopback-secret",
          side: "right",
        });
        if (hostSnap.pairing_uri) {
          await app.clientProc.send<ClientSnap>({ op: "pair", uri: hostSnap.pairing_uri });
        }
        await app.settle();
        await app.clientProc.send<ClientSnap>({ op: "ping" });
        break;
      }
      case "theme_sync":
        await app.hostProc.send<HostSnap>({ op: "theme_sync", slug: a.slug, name: a.slug });
        break;
      case "enter_wing":
        await app.hostProc.send<HostSnap>({ op: "enter_wing", pos: 0.5 });
        break;
      case "pointer_move":
        await app.hostProc.send<HostSnap>({ op: "pointer_rel", dx: a.dx, dy: a.dy });
        break;
      case "click":
        await app.hostProc.send<HostSnap>({ op: "button", button: 272, state: 1 });
        await app.hostProc.send<HostSnap>({ op: "button", button: 272, state: 0 });
        break;
      case "key_tap":
        await app.hostProc.send<HostSnap>({ op: "key", keycode: a.keycode, state: 1 });
        await app.hostProc.send<HostSnap>({ op: "key", keycode: a.keycode, state: 0 });
        break;
      case "throw_web": {
        app.paneSeq += 1;
        await app.hostProc.send<HostSnap>({
          op: "pane_throw_web",
          pane_id: `web-${app.paneSeq}`,
          url: "https://omarchy.org/manual",
          title: "Manual",
          scroll_y: 240,
        });
        break;
      }
      case "throw_pty": {
        app.paneSeq += 1;
        await app.hostProc.send<HostSnap>({
          op: "pane_throw_pty",
          pane_id: `pty-${app.paneSeq}`,
          stream_id: `mux-${app.paneSeq}`,
          title: "Shell",
          stdout: "ok-wing\r\n",
        });
        break;
      }
      case "clipboard":
        await app.hostProc.send<HostSnap>({ op: "clipboard_text", text: a.text });
        break;
      case "panic_escape":
        await app.hostProc.send<HostSnap>({ op: "panic_escape" });
        break;
      case "watchdog_timeout":
        await app.hostProc.send<HostSnap>({ op: "watchdog_tick", advance_ms: 500 });
        break;
      case "disconnect":
        await app.hostProc.send<HostSnap>({ op: "disconnect" });
        break;
    }
    await app.settle();
    return { host: app.lastHost, client: app.lastClient };
  },
  async round(app, actions) {
    // Drive overlapping concurrent actions against real TCP + UDP sockets in the same round
    const results = await Promise.all(
      actions.map(async (a) => {
        if (a.op === "pointer_move") {
          await app.hostProc.send<HostSnap>({ op: "pointer_rel", dx: a.dx, dy: a.dy });
          return { host: app.lastHost, client: app.lastClient };
        }
        if (a.op === "theme_sync") {
          await app.hostProc.send<HostSnap>({ op: "theme_sync", slug: a.slug, name: a.slug });
          return { host: app.lastHost, client: app.lastClient };
        }
        return await this.act!(app, a, {} as never);
      }),
    );
    await app.settle();
    return results.map(() => ({ host: app.lastHost, client: app.lastClient }));
  },
  async observe(app) {
    await app.settle();
    return { host: app.lastHost, client: app.lastClient };
  },
  async close(app) {
    await app.close();
  },
});

export default test<Act, RefState, { wing: typeof wingPair }>({
  id: "opad-wing-two-process",
  maxSteps: 16,
  concurrency: 2,
  hosts: { wing: wingPair },
  state: () => ({
    expectedTheme: null,
    expectedPanes: [],
    expectedClipboard: null,
    minPtyBytes: 0,
    escapedOrDisconnected: true,
  }),
  choices(w): Choice<Act>[] {
    const snap = w.snapshots.wing;
    if (!snap || !snap.client.connected) {
      return [choice<Act>({ op: "pair" }, 5)];
    }
    return [
      choice<Act>({ op: "theme_sync", slug: "tokyo-night" }, 2),
      choice<Act>({ op: "theme_sync", slug: "catppuccin" }, 2),
      choice<Act>({ op: "enter_wing" }, 3),
      choice<Act>({ op: "pointer_move", dx: 40, dy: 15 }, 3),
      choice<Act>({ op: "pointer_move", dx: -1500, dy: 0 }, 2),
      choice<Act>({ op: "click" }, 2),
      choice<Act>({ op: "key_tap", keycode: 30 }, 2),
      choice<Act>({ op: "throw_web" }, 2),
      choice<Act>({ op: "throw_pty" }, 2),
      choice<Act>({ op: "clipboard", text: "offline-wing-clip" }, 2),
      choice<Act>({ op: "panic_escape" }, 2),
      choice<Act>({ op: "watchdog_timeout" }, 2),
      choice<Act>({ op: "disconnect" }, 1),
    ];
  },
  act(w, a) {
    if (a.op === "panic_escape" || a.op === "watchdog_timeout" || a.op === "disconnect") {
      w.state.escapedOrDisconnected = true;
    } else if (a.op === "enter_wing") {
      w.state.escapedOrDisconnected = false;
    }
    w.hosts.wing.send(a);
  },
  check(w) {
    const snap = w.snapshots.wing;
    if (!snap) return;

    // Invariant 1: Cursor bounds always finite and clamped to Fold display (1224 x 924)
    assert(
      snap.client.cursor_x >= 0 && snap.client.cursor_x <= 1223,
      "cursor-x-in-bounds",
      `cursor_x=${snap.client.cursor_x} out of bounds`,
    );
    assert(
      snap.client.cursor_y >= 0 && snap.client.cursor_y <= 923,
      "cursor-y-in-bounds",
      `cursor_y=${snap.client.cursor_y} out of bounds`,
    );

    // Invariant 2: When disconnected, ZERO stuck inputs & host owns monitor
    if (!snap.client.connected) {
      expect(snap.client.held_buttons, "no-stuck-buttons-disconnected").toEqual(0);
      expect(snap.client.held_keys, "no-stuck-keys-disconnected").toEqual(0);
      expect(snap.client.cursor_visible, "cursor-hidden-disconnected").toEqual(false);
      expect(snap.host.active_monitor, "host-owns-monitor-disconnected").toEqual("Host");
    }

    // Invariant 3: Whenever host is on Host monitor, client has ZERO held buttons or keys
    if (snap.host.active_monitor === "Host") {
      expect(snap.client.held_buttons, "no-stuck-buttons-on-host").toEqual(0);
      expect(snap.client.held_keys, "no-stuck-keys-on-host").toEqual(0);
    }

    // Invariant 4: Theme synced on host propagates to connected client
    if (snap.client.connected && snap.host.last_theme !== null) {
      expect(snap.client.theme_slug, "theme-synced").toEqual(snap.host.last_theme);
    }

    // Invariant 5: Clipboard synced on host propagates intact to connected client
    if (snap.client.connected && snap.host.last_clipboard !== null) {
      expect(snap.client.clipboard_text, "clipboard-synced").toEqual(snap.host.last_clipboard);
    }
  },
});
