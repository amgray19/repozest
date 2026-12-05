# RepoCleaner design notes

Studio Design Spec v2 is the default. RepoCleaner is a native Mac utility, so these departures are recorded (owner-approved direction "full macOS 26 treatment", 2026-12-05):

1. **Type and icons are the system's.** SF Pro text styles and SF Symbols, not Barlow Condensed, Hanken Grotesk, and Ionicons. A Mac developer tool that ignores the system type ramp and Dynamic Type reads as foreign, and HIG controls (Form, Table, Settings tabs) only behave correctly with system fonts.
2. **No custom header model.** The window uses the system toolbar, which macOS 26 renders as Liquid Glass. The spec's HeaderCircleButton and 22 pt caps nav title are React Native patterns with no Mac equivalent.
3. **Liquid Glass stays on the navigation layer**: toolbar and sidebar only. Content cards are quiet raised panels (`.background.secondary`, 1 pt separator stroke). Only the Run button is tinted (`.glassProminent` in brand teal).

What carries over from the spec: measured contrast held by a test (`brandColorsPassContrast`), accent marks what is tappable, hierarchy by size and weight, two stroke weights, US English.

Brand seam: provisional teal (`Palette`). The final accent, icon (an Icon Composer `.icon` for macOS 26), and name come from the LeftwardLabs brand pass.
