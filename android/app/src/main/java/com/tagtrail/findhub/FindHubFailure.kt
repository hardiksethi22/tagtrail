package com.tagtrail.findhub

enum class FindHubFailureCode(val wireCode: String) {
    AUTHENTICATION_REQUIRED("authentication-required"),
    CREDENTIALS_LOCKED("credentials-locked"),
    UNSUPPORTED_DEVICE("unsupported-device"),
    RATE_LIMITED("rate-limited"),
    NETWORK_UNAVAILABLE("network-unavailable"),
    TIMEOUT("timeout"),
    PROTOCOL_ERROR("protocol-error"),
    DECRYPTION_ERROR("decryption-error"),
    INTERNAL_ERROR("internal-error"),
}

class FindHubFailure(
    val code: FindHubFailureCode,
    val retryAfterMs: Long? = null,
    override val message: String? = null,
    cause: Throwable? = null,
) : Exception(message ?: code.wireCode, cause) {
    val retryAtMs: Long?
        get() = retryAfterMs?.let { System.currentTimeMillis() + it }
}
