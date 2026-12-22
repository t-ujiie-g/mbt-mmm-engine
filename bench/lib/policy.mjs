// The content security policy an application is served with, but for connect-src, which lets the
// page fetch the engine wasm from its own origin.
export const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'";
