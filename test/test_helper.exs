# Send every Req call, including ExAws's, to the stub in the test. Nothing reaches the network.
Req.default_options(plug: {Req.Test, ElpaisRss})

ExUnit.start()
