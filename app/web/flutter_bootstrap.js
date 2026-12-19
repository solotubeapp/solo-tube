{{flutter_js}}
{{flutter_build_config}}

// Serve CanvasKit from our own host (no third-party CDN at startup).
_flutter.loader.load({
  config: { canvasKitBaseUrl: "canvaskit/" },
  onEntrypointLoaded: async function (engineInitializer) {
    const appRunner = await engineInitializer.initializeEngine();
    await appRunner.runApp();
    const s = document.getElementById("splash");
    if (s) s.remove();
  },
});
