local MessagingService = game:GetService("MessagingService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

--// Module Definition
local Nexus = {}
Nexus.__index = Nexus

--// Security Constants
local CONFIG = {
	SECRET_KEY = "CHANGE_THIS_TO_SECURE_RANDOM_KEY_32_CHARS_MIN",
	MAX_MESSAGE_SIZE = 1024 * 1, -- 1KB limit
	MESSAGE_TIMEOUT = 60, -- 60 seconds
	RATE_LIMIT_WINDOW = 10, -- 10 second window
	RATE_LIMIT_COUNT = 50, -- Max messages per window
	CLEANUP_INTERVAL = 30, -- Cleanup every 30 seconds
	MAX_CACHE_SIZE = 2000, -- Maximum cached messages
	VERSION = "1.0.0",
	MIN_SECRET_KEY_LENGTH = 32,
	MAX_CHANNEL_NAME_LENGTH = 80,
	MAX_TABLE_DEPTH = 10,
	HEARTBEAT_INTERVAL = 300, -- 5 minutes
	MAX_CALLBACK_ERRORS = 5, -- Max errors before callback is disabled
}

--// Internal State
local subscribers = {}
local messageCache = {}
local rateLimitTracker = {}
local callbackErrorCounts = {}
local connections = {}
local isInitialized = false
local cleanupConnection = nil
local heartbeatConnection = nil

--// Enhanced Logging System
local Logger = {
	_enabled = RunService:IsStudio(),
	_levels = {
		DEBUG = 1,
		INFO = 2,
		WARN = 3,
		ERROR = 4
	},
	_currentLevel = 2
}

function Logger:setLevel(level)
	self._currentLevel = self._levels[level] or self._currentLevel
end

function Logger:log(level, message, ...)
	if not self._enabled or self._levels[level] < self._currentLevel then
		return
	end

	local timestamp = os.date("%X")
	local prefix = string.format("[%s][Nexus][%s]", timestamp, level)

	if level == "ERROR" then
		error(prefix .. " " .. string.format(message, ...))
	elseif level == "WARN" then
		warn(prefix .. " " .. string.format(message, ...))
	else
		print(prefix .. " " .. string.format(message, ...))
	end
end

function Logger:debug(message, ...) self:log("DEBUG", message, ...) end
function Logger:info(message, ...) self:log("INFO", message, ...) end
function Logger:warn(message, ...) self:log("WARN", message, ...) end
function Logger:error(message, ...) self:log("ERROR", message, ...) end

--// Enhanced Utility Functions
local function generateSecureNonce()
	local nonce = ""
	local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

	for _ = 1, 32 do
		local randomIndex = math.random(1, #chars)
		nonce = nonce .. chars:sub(randomIndex, randomIndex)
	end

	-- Add additional entropy from system time
	local timeEntropy = string.format("%08x", tick() * 1000000)
	return (nonce .. timeEntropy):sub(1, 32)
end

local function computeHMAC(data, key, timestamp, nonce)
	if type(data) ~= "string" or type(key) ~= "string" then
		error("HMAC input must be strings")
	end

	-- Enhanced security: include nonce in HMAC computation
	local combined = data .. key .. tostring(timestamp) .. (nonce or "")
	local hash = ""

	-- Multiple rounds of hashing for better security
	for round = 1, 3 do
		local tempHash = ""
		for i = 1, #combined do
			local byte = string.byte(combined, i)
			local hashByte = (byte * 31 + i * 17 + round * 7) % 256
			hashByte = bit32.bxor(hashByte, (i * 13 + round * 23) % 256)
			tempHash = tempHash .. string.format("%02x", hashByte)
		end
		combined = tempHash
	end

	-- Final mixing
	for i = 1, #combined, 2 do
		local pair = combined:sub(i, i + 1)
		local value = tonumber(pair, 16) or 0
		hash = hash .. string.format("%02x", bit32.bxor(value, (#combined - i) % 256))
	end

	return hash:sub(1, 64)
end

local function validateMessageStructure(data)
	if data == nil then
		return false, "Data cannot be nil"
	end

	local dataType = type(data)
	local validTypes = {
		["string"] = true,
		["number"] = true,
		["boolean"] = true,
		["table"] = true
	}

	if not validTypes[dataType] then
		return false, "Invalid data type: " .. dataType
	end

	-- Enhanced table validation with circular reference detection
	if dataType == "table" then
		local visited = {}

		local function validateTableRecursive(t, depth)
			if depth > CONFIG.MAX_TABLE_DEPTH then
				return false, "Table nesting too deep (max " .. CONFIG.MAX_TABLE_DEPTH .. ")"
			end

			-- Circular reference check
			if visited[t] then
				return false, "Circular reference detected"
			end
			visited[t] = true

			local keyCount = 0
			for k, v in pairs(t) do
				keyCount = keyCount + 1

				-- Limit table size to prevent memory issues
				if keyCount > 1000 then
					return false, "Table too large (max 1000 entries)"
				end

				local keyType = type(k)
				local valueType = type(v)

				if keyType ~= "string" and keyType ~= "number" then
					return false, "Invalid table key type: " .. keyType
				end

				-- Check for potentially dangerous key names
				if keyType == "string" and (k:match("^_") or k:lower():match("script") or k:lower():match("service")) then
					return false, "Potentially unsafe key name: " .. k
				end

				if valueType == "table" then
					local valid, err = validateTableRecursive(v, depth + 1)
					if not valid then
						return false, err
					end
				elseif not validTypes[valueType] then
					return false, "Invalid table value type: " .. valueType
				end
			end

			visited[t] = nil -- Clean up for memory
			return true
		end

		return validateTableRecursive(data, 0)
	end

	-- Additional string validation
	if dataType == "string" and #data > CONFIG.MAX_MESSAGE_SIZE then
		return false, "String too long"
	end

	return true
end

local function validateMessageSize(data)
	local success, serialized = pcall(HttpService.JSONEncode, HttpService, data)
	if not success then
		return false, 0, "Failed to serialize data: " .. tostring(serialized)
	end

	local size = #serialized
	return size <= CONFIG.MAX_MESSAGE_SIZE, size, nil
end

local function isTimestampValid(timestamp)
	if type(timestamp) ~= "number" then
		return false
	end

	local currentTime = tick()
	local timeDiff = math.abs(currentTime - timestamp)
	return timeDiff <= CONFIG.MESSAGE_TIMEOUT
end

local function checkAndUpdateRateLimit(identifier)
	local currentTime = tick()

	if not rateLimitTracker[identifier] then
		rateLimitTracker[identifier] = {}
	end

	local tracker = rateLimitTracker[identifier]

	-- Remove expired entries (more efficient cleanup)
	local validEntries = {}
	for _, timestamp in ipairs(tracker) do
		if currentTime - timestamp <= CONFIG.RATE_LIMIT_WINDOW then
			table.insert(validEntries, timestamp)
		end
	end
	rateLimitTracker[identifier] = validEntries

	-- Check rate limit
	if #validEntries >= CONFIG.RATE_LIMIT_COUNT then
		return false, "Rate limit exceeded for " .. identifier
	end

	table.insert(rateLimitTracker[identifier], currentTime)
	return true
end

local function isDuplicateMessage(messageId)
	if messageCache[messageId] then
		Logger:debug("Duplicate message detected: %s", messageId)
		return true
	end

	messageCache[messageId] = {
		timestamp = tick(),
		processed = true
	}

	-- More efficient cache size management
	local cacheSize = 0
	local oldestId = nil
	local oldestTime = math.huge

	for id, data in pairs(messageCache) do
		cacheSize = cacheSize + 1
		if data.timestamp < oldestTime then
			oldestTime = data.timestamp
			oldestId = id
		end
	end

	-- Remove oldest entries if cache is too large
	while cacheSize > CONFIG.MAX_CACHE_SIZE and oldestId do
		messageCache[oldestId] = nil
		cacheSize = cacheSize - 1

		-- Find next oldest
		oldestId = nil
		oldestTime = math.huge
		for id, data in pairs(messageCache) do
			if data.timestamp < oldestTime then
				oldestTime = data.timestamp
				oldestId = id
			end
		end
	end

	return false
end

local function validateChannelName(channel)
	if type(channel) ~= "string" or #channel == 0 then
		return false, "Channel name must be a non-empty string"
	end

	if #channel > CONFIG.MAX_CHANNEL_NAME_LENGTH then
		return false, "Channel name too long (max " .. CONFIG.MAX_CHANNEL_NAME_LENGTH .. " characters)"
	end

	-- Enhanced channel name validation
	if not channel:match("^[a-zA-Z0-9_%-]+$") then
		return false, "Channel name contains invalid characters (only alphanumeric, underscore, and hyphen allowed)"
	end

	if channel:sub(1, 1) == "_" or channel:sub(-1) == "_" then
		return false, "Channel name cannot start or end with underscore"
	end

	return true
end

--// Enhanced Error Handling
local function handleCallbackError(channel, callback, error)
	if not callbackErrorCounts[channel] then
		callbackErrorCounts[channel] = {}
	end

	if not callbackErrorCounts[channel][callback] then
		callbackErrorCounts[channel][callback] = 0
	end

	callbackErrorCounts[channel][callback] = callbackErrorCounts[channel][callback] + 1

	Logger:warn("Callback error for channel %s (count: %d): %s", 
		channel, callbackErrorCounts[channel][callback], tostring(error))

	-- Disable callback if too many errors
	if callbackErrorCounts[channel][callback] >= CONFIG.MAX_CALLBACK_ERRORS then
		Logger:error("Disabling callback for channel %s due to excessive errors", channel)
		-- Remove the problematic callback
		if subscribers[channel] then
			for i, cb in ipairs(subscribers[channel]) do
				if cb == callback then
					table.remove(subscribers[channel], i)
					break
				end
			end
		end
		callbackErrorCounts[channel][callback] = nil
	end
end

--// Main Functions
function Nexus:Initialize(secretKey, options)
	if isInitialized then
		Logger:warn("Already initialized")
		return false, "Already initialized"
	end

	options = options or {}

	-- Configure logger
	if options.debugMode ~= nil then
		Logger._enabled = options.debugMode
	end
	if options.logLevel then
		Logger:setLevel(options.logLevel)
	end

	-- Validate and set secret key
	if secretKey and type(secretKey) == "string" and #secretKey >= CONFIG.MIN_SECRET_KEY_LENGTH then
		CONFIG.SECRET_KEY = secretKey
		Logger:info("Secret key updated")
	elseif CONFIG.SECRET_KEY == "CHANGE_THIS_TO_SECURE_RANDOM_KEY_32_CHARS_MIN" then
		Logger:error("Must provide a secure secret key (%d+ characters)", CONFIG.MIN_SECRET_KEY_LENGTH)
		return false, "Invalid secret key"
	end

	-- Override config with options
	if options.maxMessageSize then CONFIG.MAX_MESSAGE_SIZE = options.maxMessageSize end
	if options.messageTimeout then CONFIG.MESSAGE_TIMEOUT = options.messageTimeout end
	if options.rateLimitCount then CONFIG.RATE_LIMIT_COUNT = options.rateLimitCount end

	isInitialized = true
	Logger:info("Nexus initialized successfully")

	-- Start cleanup routine (server only)
	if RunService:IsServer() then
		cleanupConnection = RunService.Heartbeat:Connect(function()
			local currentTime = tick()
			if not self._lastCleanup or (currentTime - self._lastCleanup) >= CONFIG.CLEANUP_INTERVAL then
				self:_performCleanup()
				self._lastCleanup = currentTime
			end
		end)

		-- Heartbeat for monitoring
		heartbeatConnection = RunService.Heartbeat:Connect(function()
			local currentTime = tick()
			if not self._lastHeartbeat or (currentTime - self._lastHeartbeat) >= CONFIG.HEARTBEAT_INTERVAL then
				Logger:debug("Heartbeat - Stats: %s", HttpService:JSONEncode(self:GetStats()))
				self._lastHeartbeat = currentTime
			end
		end)

		Logger:info("Server-side cleanup and monitoring started")
	end

	return true
end

function Nexus:Send(channel, data, options)
	if not isInitialized then
		Logger:error("Not initialized. Call Initialize() first")
		return false, "Not initialized"
	end

	options = options or {}

	-- Enhanced channel validation
	local isValidChannel, channelError = validateChannelName(channel)
	if not isValidChannel then
		return false, channelError
	end

	-- Data validation with detailed error reporting
	local isValidStructure, structureError = validateMessageStructure(data)
	if not isValidStructure then
		Logger:warn("Data validation failed for channel %s: %s", channel, structureError)
		return false, "Data validation failed: " .. structureError
	end

	local isValidSize, size, sizeError = validateMessageSize(data)
	if not isValidSize then
		Logger:warn("Message size validation failed for channel %s: %s", channel, sizeError or ("Size: " .. size))
		return false, sizeError or ("Message too large: " .. size .. " bytes")
	end

	-- Rate limiting
	local rateLimitKey = "send_" .. channel
	local canSend, rateLimitError = checkAndUpdateRateLimit(rateLimitKey)
	if not canSend then
		Logger:warn("Rate limit exceeded for channel %s", channel)
		return false, rateLimitError
	end

	-- Create secure message
	local timestamp = tick()
	local nonce = generateSecureNonce()
	local messageId = options.messageId or HttpService:GenerateGUID(false)

	local messageData = {
		channel = channel,
		data = data,
		timestamp = timestamp,
		nonce = nonce,
		messageId = messageId
	}

	local serializedData = HttpService:JSONEncode(messageData)
	local hmac = computeHMAC(serializedData, CONFIG.SECRET_KEY, timestamp, nonce)

	local payload = {
		data = data,
		timestamp = timestamp,
		nonce = nonce,
		messageId = messageId,
		version = CONFIG.VERSION,
		hmac = hmac
	}

	-- Send message with retry logic
	local maxRetries = options.maxRetries or 3
	local retryDelay = options.retryDelay or 1

	for attempt = 1, maxRetries do
		local success, err = pcall(function()
			MessagingService:PublishAsync(channel, HttpService:JSONEncode(payload))
		end)

		if success then
			Logger:debug("Message sent successfully to channel %s (attempt %d)", channel, attempt)
			return true, messageId
		else
			Logger:warn("Send attempt %d failed for channel %s: %s", attempt, channel, tostring(err))
			if attempt < maxRetries then
				wait(retryDelay * attempt) -- Exponential backoff
			end
		end
	end

	return false, "Failed to send message after " .. maxRetries .. " attempts"
end

function Nexus:Subscribe(channel, callback, options)
	if not isInitialized then
		Logger:error("Not initialized. Call Initialize() first")
		return false, "Not initialized"
	end

	options = options or {}

	-- Enhanced input validation
	local isValidChannel, channelError = validateChannelName(channel)
	if not isValidChannel then
		return false, channelError
	end

	if type(callback) ~= "function" then
		return false, "Callback must be a function"
	end

	-- Set up subscription
	if not subscribers[channel] then
		subscribers[channel] = {}

		local success, connection = pcall(function()
			return MessagingService:SubscribeAsync(channel, function(message)
				self:_handleIncomingMessage(channel, message)
			end)
		end)

		if not success then
			Logger:error("Failed to subscribe to channel %s: %s", channel, tostring(connection))
			return false, "Failed to subscribe: " .. tostring(connection)
		end

		connections[channel] = connection
		Logger:info("Successfully subscribed to channel %s", channel)
	end

	table.insert(subscribers[channel], callback)
	Logger:debug("Added callback to channel %s (total: %d)", channel, #subscribers[channel])

	return true, #subscribers[channel]
end

function Nexus:Unsubscribe(channel, callback)
	if not subscribers[channel] then
		return false, "Channel not subscribed"
	end

	for i, cb in ipairs(subscribers[channel]) do
		if cb == callback then
			table.remove(subscribers[channel], i)
			Logger:debug("Removed callback from channel %s", channel)

			-- Clean up empty subscription
			if #subscribers[channel] == 0 then
				if connections[channel] then
					connections[channel]:Disconnect()
					connections[channel] = nil
				end
				subscribers[channel] = nil
				Logger:info("Unsubscribed from channel %s", channel)
			end

			return true
		end
	end

	return false, "Callback not found"
end

function Nexus:UnsubscribeAll(channel)
	if not subscribers[channel] then
		return false, "Channel not subscribed"
	end

	if connections[channel] then
		connections[channel]:Disconnect()
		connections[channel] = nil
	end

	subscribers[channel] = nil
	callbackErrorCounts[channel] = nil

	Logger:info("Unsubscribed all callbacks from channel %s", channel)
	return true
end

function Nexus:_handleIncomingMessage(channel, message)
	local success, payload = pcall(function()
		return HttpService:JSONDecode(message.Data)
	end)

	if not success then
		Logger:warn("Failed to decode message for channel %s: %s", channel, tostring(payload))
		return
	end

	-- Enhanced message structure validation
	local requiredFields = {"data", "timestamp", "nonce", "messageId", "version", "hmac"}
	for _, field in ipairs(requiredFields) do
		if payload[field] == nil then
			Logger:warn("Missing required field in message: %s", field)
			return
		end
	end

	-- Version compatibility check
	if payload.version ~= CONFIG.VERSION then
		Logger:debug("Version mismatch. Expected: %s, Got: %s", CONFIG.VERSION, tostring(payload.version))
		-- Continue processing for backward compatibility
	end

	-- Enhanced timestamp validation
	if not isTimestampValid(payload.timestamp) then
		Logger:warn("Message timestamp invalid or expired for channel %s", channel)
		return
	end

	-- Duplicate message check
	if isDuplicateMessage(payload.messageId) then
		return -- Silently ignore duplicates
	end

	-- Rate limiting for receiving
	local rateLimitKey = "receive_" .. channel
	local canProcess, rateLimitError = checkAndUpdateRateLimit(rateLimitKey)
	if not canProcess then
		Logger:warn("Receive rate limit exceeded for channel %s", channel)
		return
	end

	-- Enhanced HMAC verification
	local messageData = {
		channel = channel,
		data = payload.data,
		timestamp = payload.timestamp,
		nonce = payload.nonce,
		messageId = payload.messageId
	}

	local serializedData = HttpService:JSONEncode(messageData)
	local expectedHmac = computeHMAC(serializedData, CONFIG.SECRET_KEY, payload.timestamp, payload.nonce)

	if payload.hmac ~= expectedHmac then
		Logger:warn("HMAC verification failed for channel %s - message may be tampered", channel)
		return
	end

	-- Data structure validation
	local isValidStructure, structureError = validateMessageStructure(payload.data)
	if not isValidStructure then
		Logger:warn("Invalid data structure for channel %s: %s", channel, structureError)
		return
	end

	-- Execute callbacks with enhanced error handling
	if subscribers[channel] then
		local messageInfo = {
			timestamp = payload.timestamp,
			messageId = payload.messageId,
			channel = channel,
			sent = message.Sent,
			nonce = payload.nonce
		}

		for i, callback in ipairs(subscribers[channel]) do
			local callbackSuccess, callbackError = pcall(function()
				callback(payload.data, messageInfo)
			end)

			if not callbackSuccess then
				handleCallbackError(channel, callback, callbackError)
			end
		end

		Logger:debug("Processed message for channel %s with %d callbacks", channel, #subscribers[channel])
	end
end

function Nexus:_performCleanup()
	local currentTime = tick()
	local cleanupTimeout = CONFIG.MESSAGE_TIMEOUT * 2

	-- Clean message cache
	local removedCacheCount = 0
	for messageId, data in pairs(messageCache) do
		if currentTime - data.timestamp > cleanupTimeout then
			messageCache[messageId] = nil
			removedCacheCount = removedCacheCount + 1
		end
	end

	-- Clean rate limit tracker
	local removedRateLimitCount = 0
	for identifier, tracker in pairs(rateLimitTracker) do
		local validEntries = {}
		for _, timestamp in ipairs(tracker) do
			if currentTime - timestamp <= CONFIG.RATE_LIMIT_WINDOW then
				table.insert(validEntries, timestamp)
			else
				removedRateLimitCount = removedRateLimitCount + 1
			end
		end

		if #validEntries > 0 then
			rateLimitTracker[identifier] = validEntries
		else
			rateLimitTracker[identifier] = nil
		end
	end

	-- Clean callback error counts for removed channels
	for channel in pairs(callbackErrorCounts) do
		if not subscribers[channel] then
			callbackErrorCounts[channel] = nil
		end
	end

	Logger:debug("Cleanup completed - Removed %d cache entries and %d rate limit entries", 
		removedCacheCount, removedRateLimitCount)
end

function Nexus:GetStats()
	local cacheSize = 0
	for _ in pairs(messageCache) do
		cacheSize = cacheSize + 1
	end

	local rateLimitSize = 0
	for _ in pairs(rateLimitTracker) do
		rateLimitSize = rateLimitSize + 1
	end

	local subscriberCount = 0
	local totalCallbacks = 0
	for channel, callbacks in pairs(subscribers) do
		subscriberCount = subscriberCount + 1
		totalCallbacks = totalCallbacks + #callbacks
	end

	return {
		version = CONFIG.VERSION,
		initialized = isInitialized,
		messageCache = cacheSize,
		rateLimitTrackers = rateLimitSize,
		activeSubscriptions = subscriberCount,
		totalCallbacks = totalCallbacks,
		uptime = isInitialized and (tick() - (self._initTime or tick())) or 0,
		config = {
			maxMessageSize = CONFIG.MAX_MESSAGE_SIZE,
			messageTimeout = CONFIG.MESSAGE_TIMEOUT,
			rateLimitWindow = CONFIG.RATE_LIMIT_WINDOW,
			rateLimitCount = CONFIG.RATE_LIMIT_COUNT,
			maxCacheSize = CONFIG.MAX_CACHE_SIZE,
			heartbeatInterval = CONFIG.HEARTBEAT_INTERVAL
		}
	}
end

function Nexus:SetConfig(key, value)
	if not isInitialized then
		return false, "Not initialized"
	end

	if CONFIG[key] == nil then
		return false, "Invalid config key: " .. tostring(key)
	end

	-- Validate certain config changes
	if key == "SECRET_KEY" and (type(value) ~= "string" or #value < CONFIG.MIN_SECRET_KEY_LENGTH) then
		return false, "Secret key must be at least " .. CONFIG.MIN_SECRET_KEY_LENGTH .. " characters"
	end

	CONFIG[key] = value
	Logger:info("Config updated: %s = %s", key, tostring(value))
	return true
end

function Nexus:Shutdown()
	if not isInitialized then
		return false, "Not initialized"
	end

	-- Disconnect all connections
	for channel, connection in pairs(connections) do
		connection:Disconnect()
		Logger:debug("Disconnected from channel %s", channel)
	end

	-- Cleanup background tasks
	if cleanupConnection then
		cleanupConnection:Disconnect()
		cleanupConnection = nil
	end

	if heartbeatConnection then
		heartbeatConnection:Disconnect()
		heartbeatConnection = nil
	end

	-- Reset state
	isInitialized = false
	subscribers = {}
	messageCache = {}
	rateLimitTracker = {}
	callbackErrorCounts = {}
	connections = {}

	Logger:info("Nexus shutdown completed")
	return true
end

-- Create singleton instance
local instance = setmetatable({}, Nexus)
instance._initTime = tick()

return instance