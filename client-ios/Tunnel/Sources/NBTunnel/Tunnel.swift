import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

public struct Destination: Codable, Equatable {
    public let host: String
    public let port: Int
    public let user: String
    public let hostKey: String
}

public enum TunnelError: Error {
    case wrongHost, unauthorized, disconnected
}

public func publicKey(for key: Curve25519.Signing.PrivateKey) -> String {
    String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey)
}

private final class Authentication: NIOSSHClientUserAuthenticationDelegate, NIOSSHClientServerAuthenticationDelegate {
    private let host: NIOSSHPublicKey
    private var offer: NIOSSHUserAuthenticationOffer?

    init(_ destination: Destination, key: Curve25519.Signing.PrivateKey) throws {
        host = try NIOSSHPublicKey(openSSHPublicKey: destination.hostKey)
        offer = .init(username: destination.user, serviceName: "ssh-connection",
                      offer: .privateKey(.init(privateKey: .init(ed25519Key: key))))
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if hostKey == host { validationCompletePromise.succeed(()) }
        else { validationCompletePromise.fail(TunnelError.wrongHost) }
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard availableMethods.contains(.publicKey), let offer else {
            nextChallengePromise.fail(TunnelError.unauthorized)
            return
        }
        self.offer = nil
        nextChallengePromise.succeed(offer)
    }
}

private final class Handshake: ChannelInboundHandler {
    typealias InboundIn = Any
    let ready: EventLoopPromise<Void>
    init(_ ready: EventLoopPromise<Void>) { self.ready = ready }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { ready.succeed(()) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        ready.fail(error)
        context.close(promise: nil)
    }
}

// Both sides are confined to the same event loop. Stop reading when the peer backs up.
private final class Relay: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    let peer: Channel
    init(_ peer: Channel) { self.peer = peer }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.write(unwrapInboundIn(data), promise: nil)
    }
    func channelReadComplete(context: ChannelHandlerContext) { peer.flush() }
    func channelWritabilityChanged(context: ChannelHandlerContext) {
        peer.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { [peer] _ in
            peer.close(promise: nil)
        }
    }
    func channelInactive(context: ChannelHandlerContext) { peer.close(promise: nil) }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

private final class Payload: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .channel = message.type, case .byteBuffer(let bytes) = message.data else {
            context.close(promise: nil)
            return
        }
        context.fireChannelRead(wrapInboundOut(bytes))
    }
    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let message = SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))
        context.write(wrapOutboundOut(message), promise: promise)
    }
}

public final class Tunnel {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let parent: Channel
    private var listeners: [Int: Channel] = [:]
    public var isOpen: Bool { parent.isActive }
    public func port(for service: Int) -> Int? { listeners[service]?.localAddress?.port }

    /// Blocking setup, called only on a dedicated worker. Each process gets random local ports.
    public init(_ destination: Destination, key: Curve25519.Signing.PrivateKey) throws {
        let auth = try Authentication(destination, key: key)
        let loop = Self.group.next()
        let ready = loop.makePromise(of: Void.self)
        let bootstrap = ClientBootstrap(group: loop).connectTimeout(.seconds(4)).channelInitializer { channel in
            loop.makeCompletedFuture {
                let handler = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: auth)),
                    allocator: channel.allocator, inboundChildChannelInitializer: nil)
                try channel.pipeline.syncOperations.addHandler(handler)
                try channel.pipeline.syncOperations.addHandler(Handshake(ready))
            }
        }
        do {
            parent = try bootstrap.connect(host: destination.host, port: destination.port).wait()
        } catch {
            ready.fail(error)
            throw error
        }
        parent.closeFuture.whenComplete { _ in ready.fail(TunnelError.disconnected) }
        let timer = loop.scheduleTask(in: .seconds(5)) { ready.fail(TunnelError.disconnected) }
        defer { timer.cancel() }
        do {
            try ready.futureResult.wait()
            for service in [6016, 6017, 6018] {
                let listener = try ServerBootstrap(group: loop)
                    .childChannelInitializer { [parent] local in
                        guard parent.isActive, let origin = local.remoteAddress else {
                            return loop.makeFailedFuture(TunnelError.disconnected)
                        }
                        let stream = loop.makePromise(of: Channel.self)
                        do {
                            let ssh = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                            let target = SSHChannelType.DirectTCPIP(targetHost: "127.0.0.1", targetPort: service,
                                                                    originatorAddress: origin)
                            ssh.createChannel(stream, channelType: .directTCPIP(target)) { remote, _ in
                                loop.makeCompletedFuture {
                                    try remote.pipeline.syncOperations.addHandler(Payload())
                                    try remote.pipeline.syncOperations.addHandler(Relay(local))
                                    try local.pipeline.syncOperations.addHandler(Relay(remote))
                                }
                            }
                        } catch { stream.fail(error) }
                        return stream.futureResult.map { _ in () }
                    }
                    .bind(host: "127.0.0.1", port: 0).wait()
                listeners[service] = listener
                parent.closeFuture.whenComplete { _ in listener.close(promise: nil) }
            }
            guard isOpen else { throw TunnelError.disconnected }
        } catch {
            parent.close(promise: nil)
            throw error
        }
    }

    public func close() { parent.close(promise: nil) }
    deinit { close() }
}
