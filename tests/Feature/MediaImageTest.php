<?php

namespace Tests\Feature;

use Illuminate\Support\Facades\File;
use Tests\TestCase;

class MediaImageTest extends TestCase
{
    private string $folder;

    protected function setUp(): void
    {
        parent::setUp();
        $this->folder = 'media-test-'.bin2hex(random_bytes(4));
        File::ensureDirectoryExists(storage_path('app/'.$this->folder));
        $image = imagecreatetruecolor(300, 200);
        imagepng($image, storage_path("app/{$this->folder}/photo.png"));
        File::put(storage_path("app/{$this->folder}/notes.png"), 'not an image');
    }

    protected function tearDown(): void
    {
        File::deleteDirectory(storage_path('app/'.$this->folder));
        parent::tearDown();
    }

    public function test_original_and_resized_images_are_served(): void
    {
        $this->get("/image/{$this->folder}/photo.png")->assertOk()->assertHeader('Content-Type', 'image/png');

        $resized = $this->get("/image/{$this->folder}/photo.png/80x80")->assertOk()->assertHeader('Content-Type', 'image/png');
        [$width, $height] = getimagesizefromstring($resized->getContent());
        $this->assertSame([80, 80], [$width, $height]);
    }

    public function test_bad_requests_return_not_found(): void
    {
        foreach (['photo.png/2001x10', 'photo.png/0x10', 'photo.png/abc', 'missing.png', 'notes.png/80x80'] as $path) {
            $this->get("/image/{$this->folder}/$path")->assertNotFound();
        }
    }
}
