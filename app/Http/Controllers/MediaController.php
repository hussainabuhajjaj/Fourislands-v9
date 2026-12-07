<?php

namespace App\Http\Controllers;

use Illuminate\Support\Facades\File;
use Intervention\Image\ImageManager;

class MediaController extends Controller
{
    private const MAX_SIDE = 2000;

    public function photo($folder, $path, $size = null)
    {
        $path = storage_path("app/$folder/".$path);
        abort_unless(File::isFile($path), 404);
        $headers = ['CF-Cache-Status' => 'HIF', 'Cache-Control' => 'max-age=604800, public'];

        if ($size === null) {
            return response()->file($path, $headers + ['Content-Type' => File::mimeType($path)]);
        }

        // Bounded sizes keep a public URL from forcing huge in-memory resizes.
        abort_unless(preg_match('/\A([1-9]\d{0,3})x([1-9]\d{0,3})\z/', $size, $match)
            && $match[1] <= self::MAX_SIDE && $match[2] <= self::MAX_SIDE, 404);
        try {
            $image = ImageManager::gd()->read($path)->coverDown((int) $match[1], (int) $match[2])->encode();
        } catch (\Intervention\Image\Exceptions\RuntimeException) {
            abort(404);
        }

        return response((string) $image, 200, $headers + ['Content-Type' => $image->mediaType()]);
    }
}
