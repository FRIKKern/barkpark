"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import Script from "next/script";
import type { GraphNode, GraphEdge } from "@/lib/graph";
import type { GraphMatch } from "@/lib/hovered-doc-context";

/* ── renderer contract (mirrors public/bp-graph.js public surface) ──────── */

/** Options accepted by `window.BarkparkGraphRenderer`. Only the subset we use. */
interface GraphRendererOpts {
  theme?: "dark" | "light" | "auto";
  rootId?: string | null;
  fullColor?: boolean;
  flow?: boolean;
  reducedMotion?: boolean;
  /** Suppress the renderer's own in-canvas search box — the host (finder) owns
   * search and drives the graph via `setMatches`. */
  externalSearch?: boolean;
  onNodeClick?: (node: GraphNode) => void;
  onNodeHover?: (node: GraphNode | null) => void;
}

/** The controller `window.BarkparkGraphRenderer(...)` returns. */
interface GraphController {
  update: (
    nodes: GraphNode[],
    edges: GraphEdge[],
    opts?: { rootId?: string | null; titlesOnly?: boolean },
  ) => void;
  fit: () => void;
  setError: (on: boolean) => void;
  setFetching: (on: boolean) => void;
  /** Emphasize each match by weight and dim the rest; `null` clears the filter. */
  setMatches: (matches: GraphMatch[] | null) => void;
  /** Focus the node whose `doc_id` matches (same hop-cascade as a real hover);
   * `null` clears it. Drives the list→graph half of the hover bridge. */
  setHovered: (docId: string | null) => void;
  /** Re-skin the live canvas to a new theme without destroy/recreate. `"auto"`
   * defers to the renderer's own matchMedia resolution; `"dark"`/`"light"` force
   * it. The host pushes the site's real `document.documentElement.dataset.theme`
   * here on every toggle (the renderer's `"auto"` never reads the DOM). */
  setTheme: (theme: "dark" | "light" | "auto") => void;
  destroy: () => void;
}

/** The site's theme lives on `document.documentElement.dataset.theme` (flipped
 * by theme-toggle.tsx). Read it as the renderer's theme source — its own `"auto"`
 * resolves via matchMedia ONLY and never sees the DOM, so a user who toggled
 * against OS preference would otherwise get a mismatched graph. Missing/unknown
 * value ⇒ `"auto"`, letting the renderer fall back to matchMedia. */
function domTheme(): "dark" | "light" | "auto" {
  const t = document.documentElement.dataset.theme;
  return t === "dark" || t === "light" ? t : "auto";
}

type GraphRendererFactory = (
  container: HTMLElement,
  data: { nodes: GraphNode[]; edges: GraphEdge[] },
  opts?: GraphRendererOpts,
) => GraphController;

declare global {
  interface Window {
    BarkparkGraphRenderer?: GraphRendererFactory;
  }
}

/* ── props ──────────────────────────────────────────────────────────────── */

export interface GraphViewProps {
  /** Caption and controls that only apply to a working graph. */
  children?: React.ReactNode;
  nodes: GraphNode[];
  edges: GraphEdge[];
  /** Accent / anchor node id — the highest-degree node, per lib/graph. */
  rootId?: string | null;
  /** Forwarded to the renderer — a node was clicked (phantoms never fire). */
  onNodeClick?: (node: GraphNode) => void;
  /** Forwarded to the renderer — hover entered a node, or null on leave. */
  onNodeHover?: (node: GraphNode | null) => void;
  /** The host finder's visible results with per-result score weights — the graph
   * keeps these lit (size/color/label scaled by weight) and dims the rest.
   * `null`/undefined = no filter (full graph). */
  matches?: GraphMatch[] | null;
  /** Doc-id currently hovered elsewhere (a finder result row). The graph focuses
   * the matching node with the same cascade as an in-canvas hover. `null` = none. */
  hoveredId?: string | null;
  /** Extra classes on the host div. It is always `relative` + full-size. */
  className?: string;
}

/**
 * Thin React wrapper over the self-contained vanilla Canvas2D renderer at
 * `public/bp-graph.js`. The renderer creates its OWN `<canvas>` inside the host
 * div (which therefore needs a real height and a relative position — both set
 * here), owns one rAF loop, and ships its own Obsidian-style search box + hover
 * hop-cascade. We never touch the canvas; we only construct/destroy/update the
 * controller and forward node click/hover out as React callbacks.
 *
 * A cached script can start immediately. A slow download can still replace the
 * notice with the graph. On a third visit during one download, next/script calls
 * onReady too early and never calls onLoad, so the notice also looks for the
 * renderer itself. A renderer that failed to start is not retried.
 */
export function GraphView({
  children,
  nodes,
  edges,
  rootId = null,
  onNodeClick,
  onNodeHover,
  matches = null,
  hoveredId = null,
  className,
}: GraphViewProps) {
  const hostRef = useRef<HTMLDivElement | null>(null);
  const ctlRef = useRef<GraphController | null>(null);
  const [status, setStatus] = useState<"loading" | "ready" | "unavailable" | "failed">(() =>
    typeof window !== "undefined" && window.BarkparkGraphRenderer ? "ready" : "loading",
  );
  function scriptLoaded() {
    setStatus(window.BarkparkGraphRenderer ? "ready" : "unavailable");
  }

  // Only real document titles can change in place. The renderer uses a
  // phantom's title as part of its identity. Node order matters too.
  const graph = useMemo(
    () => ({
      nodes,
      edges,
      rootId,
      layout: JSON.stringify([
        rootId,
        nodes.map((node) => (node.phantom ? node : { ...node, title: undefined })),
        edges,
      ]),
    }),
    [nodes, edges, rootId],
  );
  const graphRef = useRef(graph);
  useEffect(() => {
    const prev = graphRef.current;
    const titlesOnly = prev.layout === graph.layout;
    if (titlesOnly && graph.nodes.every((node, i) => node.title === prev.nodes[i].title)) {
      return;
    }
    graphRef.current = graph;
    ctlRef.current?.update(graph.nodes, graph.edges, { rootId: graph.rootId, titlesOnly });
  }, [graph]);

  // Latest callbacks in a ref so the renderer's long-lived closures always call
  // the current handler without us re-constructing the renderer on every render.
  // Synced in an effect (not during render) — refs are write-only post-commit.
  const clickRef = useRef(onNodeClick);
  const hoverRef = useRef(onNodeHover);
  useEffect(() => {
    clickRef.current = onNodeClick;
    hoverRef.current = onNodeHover;
  }, [onNodeClick, onNodeHover]);

  useEffect(() => {
    if (status === "loading") {
      const timeout = setTimeout(scriptLoaded, 10_000);
      return () => clearTimeout(timeout);
    }
    if (status === "unavailable") {
      const poll = setInterval(() => {
        if (window.BarkparkGraphRenderer) setStatus("ready");
      }, 250);
      return () => clearInterval(poll);
    }
    const host = hostRef.current;
    if (status !== "ready" || !host) return;
    try {
      // The data may have changed while the renderer script was loading.
      const { nodes, edges, rootId } = graphRef.current;
      const controller = window.BarkparkGraphRenderer?.(
        host,
        { nodes, edges },
        {
          theme: domTheme(),
          fullColor: false,
          rootId,
          externalSearch: true,
          onNodeClick: (node) => clickRef.current?.(node),
          onNodeHover: (node) => hoverRef.current?.(node),
        },
      );
      // Without a 2D canvas the renderer returns a stub with no finder methods.
      if (
        typeof controller?.setMatches !== "function" ||
        typeof controller.setHovered !== "function"
      ) {
        controller?.destroy();
        throw new Error("Graph unavailable");
      }
      ctlRef.current = controller;
    } catch {
      setStatus("failed");
      return;
    }

    return () => {
      ctlRef.current?.destroy();
      ctlRef.current = null;
    };
  }, [status]);

  // Apply the current search and hover when a delayed renderer starts, too.
  useEffect(() => {
    ctlRef.current?.setMatches(matches);
  }, [matches, status]);

  useEffect(() => {
    ctlRef.current?.setHovered(hoveredId);
  }, [hoveredId, status]);

  // THEME (site → graph) — theme-toggle.tsx flips
  // `document.documentElement.dataset.theme` and broadcasts `bp:themechange`.
  // The renderer's own `"auto"` resolves via matchMedia only and never reads the
  // DOM, so we push the DOM's truth into the live controller on every toggle for
  // an in-place re-skin (no destroy/recreate — layout, camera and filter survive).
  useEffect(() => {
    const onThemeChange = () => ctlRef.current?.setTheme(domTheme());
    window.addEventListener("bp:themechange", onThemeChange);
    return () => window.removeEventListener("bp:themechange", onThemeChange);
  }, []);

  return (
    <>
      <Script
        src="/bp-graph.js"
        strategy="afterInteractive"
        onReady={scriptLoaded}
        onLoad={scriptLoaded}
        onError={() => setStatus("unavailable")}
      />
      <div
        // THE CROSS-EDITION MOUNT MARKER. `[data-bp-graph-mount]` exists in
        // the DOM if and only if this subtree rendered, on BOTH flagship
        // editions — the Astro one portals its pane into `#bp-graph-slot`, the
        // Next one mounts GraphView directly, and a smoke keyed on either of
        // those shapes is blind to the other. (The live journey harness asserted
        // `#bp-graph-slot` children: on the Next edition that selector is absent
        // so the phone arm passed VACUOUSLY and the desktop arm failed a working
        // graph.) Presence of the marker is the claim; never a class, never a id.
        data-bp-graph-mount=""
        // The renderer injects an absolutely-positioned canvas filling this box,
        // so it needs `relative` + a real height. The parent gives it height;
        // min-h is a floor so it never collapses to 0 during layout.
        className={`relative h-full w-full min-h-[20rem] ${className ?? ""}`}
      >
        {status === "ready" ? (
          <>
            {children}
            <div ref={hostRef} className="relative h-full w-full" />
          </>
        ) : (
          <p
            role="status"
            className="flex h-full items-center justify-center px-8 text-center text-sm text-zinc-300"
          >
            {status === "loading"
              ? "Loading the graph…"
              : "The graph is unavailable. Search on the left and open a result to read a document."}
          </p>
        )}
      </div>
    </>
  );
}
