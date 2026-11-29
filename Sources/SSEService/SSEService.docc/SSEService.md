# ``SSEService``

A Server-Sent Events client that delivers each event of a `text/event-stream` response as soon as its bytes arrive.

## Overview

``/EventStream`` holds `Event`, a value with one event's type, data, ID and reconnection interval.

`import SSEService` imports every module. Each module also has its own documentation and can be
imported on its own.

```swift
import SSEService

let event = Event(data: "hello")
print(event.type)  // message
```

## Topics

### Modules

- ``/EventStream``
