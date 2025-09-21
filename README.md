# SafeServerComm Module Documentation

`SafeServerComm` is a secure, robust server-to-server communication module for Roblox, built on top of `MessagingService`.  
It provides features such as encryption (HMAC-based integrity verification), rate limiting, duplicate filtering, structured validation, and monitoring.

---

## Features
- **Secure Messaging**: HMAC verification with nonce + timestamp to prevent tampering.
- **Rate Limiting**: Configurable message send/receive rate limits.
- **Duplicate Filtering**: Prevents duplicate message processing.
- **Message Validation**: Deep validation for data structure, table recursion, and size.
- **Subscriptions**: Easy publish/subscribe system for server-server communication.
- **Monitoring**: Built-in heartbeat, cleanup routines, and statistics reporting.
- **Graceful Shutdown**: Proper cleanup of connections and background tasks.

---

## Installation
1. Place `SafeServerComm` as a **ModuleScript** in `ServerScriptService`.
2. Require it in a server script and initialize it with a secure key:

```lua
local SafeServerComm = require(game.ServerScriptService.SafeServerComm)

SafeServerComm:Initialize("YOUR_SUPER_SECURE_RANDOM_KEY_32+_CHARS", {
    debugMode = true, -- Enable logs in Studio
    logLevel = "INFO", -- Logging level: DEBUG, INFO, WARN, ERROR
})
```

⚠️ The secret key must be **at least 32 characters long** and the same across all servers.

---

## Usage

### Sending Messages
```lua
local success, messageId = SafeServerComm:Send("TradeChannel", {userId = 123, action = "buy"})
if success then
    print("Message sent:", messageId)
else
    warn("Send failed:", messageId)
end
```

### Subscribing to Messages
```lua
SafeServerComm:Subscribe("TradeChannel", function(data, info)
    print("Received data:", data, "from message:", info.messageId)
end)
```

### Unsubscribing
```lua
SafeServerComm:Unsubscribe("TradeChannel", myCallback)
SafeServerComm:UnsubscribeAll("TradeChannel")
```

---

## API Reference

### `SafeServerComm:Initialize(secretKey: string, options: table?)`
Initializes the module. Must be called once per server.  
- `secretKey`: Secure string (32+ chars).  
- `options`: Table with optional config overrides (`debugMode`, `logLevel`, `maxMessageSize`, etc).  
Returns `(bool, string?)`.

---

### `SafeServerComm:Send(channel: string, data: any, options: table?)`
Publishes a secure message to a channel.  
- Validates size, structure, and rate limits.  
- Retries up to `maxRetries` (default: 3).  
Returns `(bool, messageId | error)`.

---

### `SafeServerComm:Subscribe(channel: string, callback: function, options: table?)`
Subscribes to a channel. Callback receives `(data, messageInfo)`.  
Returns `(bool, subscriberCount | error)`.

---

### `SafeServerComm:Unsubscribe(channel: string, callback: function)`
Removes a specific callback from a channel.  
Returns `(bool, string | nil)`.

---

### `SafeServerComm:UnsubscribeAll(channel: string)`
Removes all callbacks from a channel.  
Returns `(bool, string | nil)`.

---

### `SafeServerComm:GetStats()`
Returns a table with current stats:
- version
- initialized
- messageCache size
- rateLimitTrackers count
- activeSubscriptions
- totalCallbacks
- uptime
- config snapshot

---

### `SafeServerComm:SetConfig(key: string, value: any)`
Updates runtime configuration.  
Returns `(bool, string | nil)`.

---

### `SafeServerComm:Shutdown()`
Gracefully shuts down the module, disconnects all channels, and resets state.  
Returns `(bool, string | nil)`.

---

## Security Notes
- Always use a strong random key (>=32 characters).
- Do not expose the secret key to clients.  
- HMAC verification ensures that only servers with the same key can exchange valid messages.
- Rate limits and duplicate detection prevent abuse and replay attacks.

---

## Example Workflow
```lua
-- Initialize
SafeServerComm:Initialize("I_LOVE_WAKFA_AND_I_LOVE_U_GOOD")

-- Subscribe to "Alerts"
SafeServerComm:Subscribe("Alerts", function(data, info)
    print("ALERT:", data.message, "at", info.timestamp)
end)

-- Send a test message
SafeServerComm:Send("Alerts", {message = "System is online"})
```

---

## Version
Current version: **1.0.0**
