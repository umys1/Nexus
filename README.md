# Nexus Module Documentation

`Nexus` is a secure, robust server-to-server communication module for Roblox, built on top of `MessagingService`.  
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
1. Place `Nexus` as a **ModuleScript** in `Nexus`.
2. Require it in a server script and initialize it with a secure key:

```lua
local Nexus = require(game.ServerScriptService.Nexus)

Nexus:Initialize("YOUR_SUPER_SECURE_RANDOM_KEY_32+_CHARS", {
    debugMode = true, -- Enable logs in Studio
    logLevel = "INFO", -- Logging level: DEBUG, INFO, WARN, ERROR
})
```

⚠️ The secret key must be **at least 32 characters long** and the same across all servers.

---

## Usage

### Sending Messages
```lua
local success, messageId = Nexus:Send("TradeChannel", {userId = 123, action = "buy"})
if success then
    print("Message sent:", messageId)
else
    warn("Send failed:", messageId)
end
```

### Subscribing to Messages
```lua
Nexus:Subscribe("TradeChannel", function(data, info)
    print("Received data:", data, "from message:", info.messageId)
end)
```

### Unsubscribing
```lua
Nexus:Unsubscribe("TradeChannel", myCallback)
Nexus:UnsubscribeAll("TradeChannel")
```

---

## API Reference

### `Nexus:Initialize(secretKey: string, options: table?)`
Initializes the module. Must be called once per server.  
- `secretKey`: Secure string (32+ chars).  
- `options`: Table with optional config overrides (`debugMode`, `logLevel`, `maxMessageSize`, etc).  
Returns `(bool, string?)`.

---

### `Nexus:Send(channel: string, data: any, options: table?)`
Publishes a secure message to a channel.  
- Validates size, structure, and rate limits.  
- Retries up to `maxRetries` (default: 3).  
Returns `(bool, messageId | error)`.

---

### `Nexus:Subscribe(channel: string, callback: function, options: table?)`
Subscribes to a channel. Callback receives `(data, messageInfo)`.  
Returns `(bool, subscriberCount | error)`.

---

### `Nexus:Unsubscribe(channel: string, callback: function)`
Removes a specific callback from a channel.  
Returns `(bool, string | nil)`.

---

### `Nexus:UnsubscribeAll(channel: string)`
Removes all callbacks from a channel.  
Returns `(bool, string | nil)`.

---

### `Nexus:GetStats()`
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

### `Nexus:SetConfig(key: string, value: any)`
Updates runtime configuration.  
Returns `(bool, string | nil)`.

---

### `Nexus:Shutdown()`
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
Nexus:Initialize("I_LOVE_WAKFA_AND_I_LOVE_U_GOOD")

-- Subscribe to "Alerts"
Nexus:Subscribe("Alerts", function(data, info)
    print("ALERT:", data.message, "at", info.timestamp)
end)

-- Send a test message
Nexus:Send("Alerts", {message = "System is online"})
```

---

## Version
Current version: **1.0.0**

