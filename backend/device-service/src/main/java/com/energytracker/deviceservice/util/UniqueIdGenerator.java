package com.energytracker.deviceservice.util;

import java.util.UUID;

/**
 * Generates positive, unique Long identifiers from a random UUID.
 *
 * <p>A UUID carries 128 random bits; we keep the 52 most-significant bits so
 * every id stays below {@code Number.MAX_SAFE_INTEGER} (2^53 - 1) and survives
 * an exact round-trip through JavaScript's {@code JSON.parse}. Collision
 * probability follows the birthday bound over 2^52 values, which is negligible
 * for any realistic number of devices. As a safety net, callers that
 * persist entities handle duplicate-key errors with a bounded retry.
 */
public final class UniqueIdGenerator {

    private UniqueIdGenerator() {
    }

    public static long nextId() {
        return UUID.randomUUID().getMostSignificantBits() >>> 12;
    }
}
