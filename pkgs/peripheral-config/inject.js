// Runs in usevia.app's page before the app starts. VIA only remembers a
// definition loaded by hand (Design tab) until the next reload, so answer
// VIA's own definition requests for boards it doesn't ship: they appear as
// officially supported. @DEFINITIONS@ is { vendorProductId: compiled v3 }.
(() => {
  const definitions = @DEFINITIONS@;
  const ids = Object.keys(definitions).map(Number);
  const json = (body, init) =>
    new Response(JSON.stringify(body), {
      ...init,
      headers: { "content-type": "application/json" },
    });

  const fetch = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : String(input), location.href);
    if (url.origin === location.origin) {
      const match = url.pathname.match(/^\/definitions\/v3\/(\d+)\.json$/);
      if (match && definitions[match[1]]) return json(definitions[match[1]]);

      if (url.pathname === "/definitions/supported_kbs.json") {
        const response = await fetch(input, init);
        const index = await response.json();
        const v3 = index.vendorProductIds.v3;
        for (const id of ids) if (!v3.includes(id)) v3.push(id);
        return json(index, { status: response.status });
      }
    }
    return fetch(input, init);
  };
})();
