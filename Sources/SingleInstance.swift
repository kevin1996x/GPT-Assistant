import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A per-user runtime lock independent of LaunchServices registration.
/// No PID file, stale-PID inference, signals, or deletion: the kernel drops
/// this advisory lock on descriptor close or process death.
final class HelperInstanceLock {
    enum Attempt {
        case acquired(HelperInstanceLock)
        case occupied
        case unsafe
    }
    private let descriptor:Int32
    private init(_ fd:Int32){descriptor=fd}
    deinit {_=close(descriptor)}

    private static func validDirectory(_ fd:Int32,strict:Bool=false)->Bool {
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode&S_IFMT==S_IFDIR,
              info.st_uid==geteuid(),info.st_mode&0o022==0 else{return false}
        return !strict || info.st_mode&0o777==0o700
    }
    private static func validFile(_ info:stat)->Bool {
        info.st_mode&S_IFMT==S_IFREG && info.st_uid==geteuid() &&
            info.st_nlink==1 && info.st_mode&0o777==0o600
    }
    static func acquire(home:URL=FileManager.default.homeDirectoryForCurrentUser)->Attempt {
        guard home.isFileURL else{return .unsafe}
        var directory=open(home.standardizedFileURL.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard directory>=0 else{return .unsafe}
        defer {_=close(directory)}
        guard validDirectory(directory) else{return .unsafe}
        // Traverse using stable directory descriptors. Existing App Support
        // parents may be 0755, but must be owned by this user and not writable
        // by others. The dedicated Runtime directory must be private.
        for component in ["Library","Application Support","GPT Assistant","Runtime"] {
            if mkdirat(directory,component,mode_t(0o700)) != 0 && errno != EEXIST {return .unsafe}
            let next=openat(directory,component,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard next>=0 else{return .unsafe}
            guard validDirectory(next,strict:component=="Runtime") else{_=close(next);return .unsafe}
            _=close(directory);directory=next
        }
        let name="helper-instance.lock"
        var fd:Int32 = -1
        // APFS may return ENOENT briefly during concurrent O_CREAT.
        // Retry only transient missing/interrupted insertion on the same
        // validated directory descriptor, never symlinks or unsafe modes.
        for attempt in 0..<6 {
            fd=openat(directory,name,O_RDWR|O_CREAT|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,mode_t(0o600))
            if fd>=0 {break}
            let failure=errno
            guard failure==ENOENT || failure==EINTR else{return .unsafe}
            if attempt<5 {usleep(10_000)}
        }
        guard fd>=0 else{return .unsafe}
        var keep=false
        defer{if !keep {_=close(fd)}}
        var info=stat()
        guard fstat(fd,&info)==0,validFile(info) else{return .unsafe}
        if flock(fd,LOCK_EX|LOCK_NB) != 0 {
            let failure=errno
            return failure==EWOULDBLOCK || failure==EAGAIN ? .occupied:.unsafe
        }
        // Ensure the name still identifies the locked, validated inode.
        var named=stat()
        guard fstatat(directory,name,&named,AT_SYMLINK_NOFOLLOW)==0,validFile(named),
              named.st_dev==info.st_dev,named.st_ino==info.st_ino else{return .unsafe}
        keep=true
        return .acquired(HelperInstanceLock(fd))
    }
}
