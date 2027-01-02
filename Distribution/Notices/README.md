# Distribution notices

The packaging scripts copy required license text to `Contents/Resources/Notices`
inside the staged application, before signing. `Distribution/notices.py` verifies
exact bytes and edition inventory, including archive readback via the distribution
verifier. Previously packaged artifacts must be rebuilt before using this gate.

| Edition | Notices |
| --- | --- |
| Legacy GitHub build | Host MIT, MediaRemoteAdapter BSD 3-Clause |
| App Store (standalone) | Host MIT only |
| App Store companion candidate | Host MIT, NotchakoExtensionKit MIT |
| Direct without updater | Host MIT, NotchakoExtensionKit MIT |
| Direct with Sparkle updater | Host MIT, NotchakoExtensionKit MIT, full Sparkle 2.11.0 LICENSE including bundled external notices |

## Exact source provenance

- Host MIT: repository `LICENSE` (unchanged).
- MediaRemoteAdapter: vendored `Vendor/mediaremote-adapter/LICENSE`, SHA-256
  `a489c16a6be195584fa0b35e28fca54abc8492eb0cc05d851dd24f522f4900a2`.
- NotchakoExtensionKit: repository LICENSE at the reviewed SDK commit
  [`c4f044518268cef392fada0f763744e52a8ef535`](https://github.com/fnzh-i/Notchako-Extensions/blob/c4f044518268cef392fada0f763744e52a8ef535/LICENSE),
  SHA-256 `42c07d8075649ed7d3de944ee7667bc1195471b434549aba40a28181b672867d`.
- Sparkle: exact upstream release tag
  [`2.11.0/LICENSE`](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE),
  SHA-256 `389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe`.
  This is the full original license, including all external licenses; not an
  abbreviated attribution or reconstructed text. It accompanies the framework
  only when the updater is compiled into the Direct package.

Extension-host packagers also validate the LICENSE of the actual resolved SDK
checkout, or explicit local SDK source, against the reviewed digest. A different
license requires a separate notice review; an ad-hoc development override does
not bypass the license gate. Signed builds require the reviewed SDK revision.

Separately distributed companion apps have their own notices and release gates.
These notices do not include companion model licenses or authorize any model
redistribution; none of those model artifacts belong to the host app.
