PipeWire on the CardputerZero. The CM0 drops out (clicks that sound like clipping)
with tiny buffers; something was running the graph at 128 frames.

    pipewire-10-cp0-latency.conf       -> ~/.config/pipewire/pipewire.conf.d/10-cp0-latency.conf
    pipewire-pulse-10-cp0-latency.conf -> ~/.config/pipewire/pipewire-pulse.conf.d/10-cp0-latency.conf

then `systemctl --user restart pipewire pipewire-pulse wireplumber`.
