# To do

Status 13 Dec. The full history of what was done is in git (`git log -p TODO.md`).

## Working now (simulator)
- Chat app with saved threads, steering while it works, the Allow card, Live Activity and background runs
- Agent on PiDurableKit; Claude straight from the phone (sign in with a Claude plan, or an API key), or Claude Code on the Mac; a screenshot every step plus the element list
- Drives the test phone (MobileGym in a web view), websites in the built-in browser, and other apps in-app ("This iPhone", developer builds: touches through testmanagerd, screen text read with Vision)
- Saved logins (Keychain; the model sees names only), Maps tools, connected MCP services
- Mac runner (`ios/AgentDriver`): the core agent drives any app through XCUITest with the accessibility tree

## In progress: tree mode
The agent drives apps from the accessibility tree, with no XCTest. `phoneuse-treehost` (Mac) serves a booted simulator over the remote-phone protocol on port 8791: the tree through CoreSimulator's accessibility channel (web pages filled in by hit-testing), taps, swipes, keys and Home as hardware events. Start the app with `-remoteURL http://127.0.0.1:8791 -remoteToken <t>`, or use `phoneuse-run`. How it works: notes/ax-tree-without-xctest.md.
- [x] Protocol ops `screen.elements`, `element.tap`, `element.set_value`; prompt and tools for tree mode
- [x] Tree host without XCTest, every op checked by hand on the simulator (13 Dec): read 0.36 s, tap, type, Return, scroll, Home, launch, capture
- [x] End to end in tree mode (13 Dec, `phoneuse-run`): Settings → General → About, "iOS 18.2", 5 steps, 54 s
- [ ] Real iPhone without XCTest: accessibility tree push + CoreDevice HID over the tunnel (quern #664), once there is a phone

## Next
- [ ] `run_shortcut`: built, not proven (the simulator has no Shortcuts app)
- [ ] Real iPhone: install, in-app control check, self-pairing over a local VPN (deferred: no phone yet)
- [ ] North star: the Amazon order end to end, with the user's Allow before Place order
- [ ] TestFlight build 3 (1.0, bundle `com.agent1ai.app`) for the public group https://testflight.apple.com/join/BwAFmgvy
- [ ] Apple's model as the free default: apply for the Private Cloud Compute entitlement
