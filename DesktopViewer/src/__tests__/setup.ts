// jsdom has no ResizeObserver; WebKit does. The page's zoom observes the stage, so every page test gets a no-op one
// (fit.test.ts stubs a scriptable one over it).
globalThis.ResizeObserver ??= class {
  observe() {}
  unobserve() {}
  disconnect() {}
}
