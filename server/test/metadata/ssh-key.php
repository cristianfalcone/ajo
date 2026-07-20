<?php

function ajo_test_validate_ssh_public_key(mixed $publicKey): string
{
    if (!is_string($publicKey)) {
        throw new UnexpectedValueException('metadata test SSH public key is unavailable');
    }

    $matches = [];
    if (preg_match('/\Assh-ed25519 ([A-Za-z0-9+\/=]+)\z/D', $publicKey, $matches) !== 1) {
        throw new UnexpectedValueException('metadata test SSH public key is unavailable');
    }

    $decoded = base64_decode($matches[1], true);
    $prefix = pack('N', 11) . 'ssh-ed25519' . pack('N', 32);
    if ($decoded === false || strlen($decoded) !== 51 || strncmp($decoded, $prefix, strlen($prefix)) !== 0) {
        throw new UnexpectedValueException('metadata test SSH public key is unavailable');
    }

    return $publicKey;
}

function ajo_test_ssh_public_key(): string
{
    try {
        return ajo_test_validate_ssh_public_key(getenv('AJO_TEST_SSH_PUBLIC_KEY'));
    } catch (UnexpectedValueException) {
        http_response_code(500);
        error_log('[ajo] [error] metadata test SSH public key is unavailable');
        exit(1);
    }
}
