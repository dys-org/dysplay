import CoreMedia
import Foundation

public enum HostClock {
    public static var clock: CMClock {
        CMClockGetHostTimeClock()
    }

    public static func now() -> CMTime {
        CMClockGetTime(clock)
    }

    public static func time(fromSystemUnits hostTime: UInt64) -> CMTime {
        CMClockMakeHostTimeFromSystemUnits(hostTime)
    }
}
