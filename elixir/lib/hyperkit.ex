defmodule Hyperkit do
  @moduledoc """
  The server's side of Hyperkit, for Phoenix apps (and any Plug app).

  Hyperkit wraps a server-rendered web app as a native iPhone, iPad and Mac
  app. Its protocol is attributes, meta tags and headers, and a server needs
  no library to speak it. This package holds the few things a server does
  with code rather than markup:

    * `Hyperkit.Shell`: whether a request or a LiveView is from the app, and
      which build of it.
    * `Hyperkit.Probe`: receiving and keeping the reports the app's
      performance probe sends (`Hyperkit.Probe.Plug`, `Hyperkit.Probe.FileStore`).
    * `Hyperkit.Components`: the probe's meta tags, as a function component.
    * `Hyperkit.Images`: a picture at the size the screen needs, made once and
      kept beside the original, and the `srcset` that asks for it.

  The protocol is `docs/protocol.md` in the Hyperkit repository.
  """
end
