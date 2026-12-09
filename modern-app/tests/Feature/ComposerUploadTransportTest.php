<?php

namespace Tests\Feature;

use App\Models\StagedUpload;
use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\File;
use Illuminate\Support\Facades\URL;
use Illuminate\Support\Str;
use Tests\TestCase;

class ComposerUploadTransportTest extends TestCase
{
    use RefreshDatabase;

    private string $uploadStorage;

    protected function setUp(): void
    {
        parent::setUp();
        $this->uploadStorage = sys_get_temp_dir().'/peoplecine-upload-transport-'.Str::uuid();
        File::ensureDirectoryExists($this->uploadStorage.'/app/private');
        $this->app->useStoragePath($this->uploadStorage);
    }

    protected function tearDown(): void
    {
        if (isset($this->uploadStorage)) {
            File::deleteDirectory($this->uploadStorage);
        }
        parent::tearDown();
    }

    public function test_upload_and_cleanup_paths_do_not_expose_the_http_origin_behind_a_proxy(): void
    {
        URL::forceRootUrl('http://127.0.0.1:7000');
        URL::forceScheme('http');
        $html = view('partials.image-uploader-v2')->render();

        $this->assertStringContainsString('data-staged-upload-url="/composer/uploads"', $html);
        $this->assertStringContainsString('data-staged-remove-url-base="/composer/uploads"', $html);
        $this->assertStringNotContainsString('127.0.0.1', $html);
        $this->assertStringNotContainsString('data-staged-upload-url="http', $html);
    }

    public function test_thai_upload_controls_and_recovery_errors_are_translated(): void
    {
        $this->app->setLocale('th');
        $html = view('partials.image-uploader-v2')->render();

        $this->assertStringContainsString('ลองอัปโหลดอีกครั้ง', $html);
        $this->assertStringContainsString('การเข้าสู่ระบบหมดอายุ', $html);
        $this->assertStringContainsString('หมดเวลารอการอัปโหลดรูปภาพ', $html);
        $this->assertStringContainsString('ใช้ไฟล์รูปภาพต้นฉบับเพื่อเก็บรักษาข้อมูล EXIF', $html);
        $this->assertStringNotContainsString('Original image kept', $html);
        $this->assertStringNotContainsString('&#x4F;', $html);
    }

    public function test_a_three_megabyte_camera_jpeg_keeps_its_original_bytes_and_exif_when_staged(): void
    {
        $file = UploadedFile::fake()->image('2017-05-20 12.57.33.jpg', 120, 80)->size(3072);
        $jpeg = File::get($file->getRealPath());
        $exif = "Exif\0\0II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0\x01\0\0\0\0\0\0\0";
        $jpeg = substr($jpeg, 0, 2)."\xff\xe1".pack('n', strlen($exif) + 2).$exif.substr($jpeg, 2);
        $original = str_pad($jpeg, 3 * 1024 * 1024, "\0");
        File::put($file->getRealPath(), $original);

        $response = $this->actingAs($this->member())->post('/composer/uploads', [
            'image' => $file,
        ], ['Accept' => 'application/json']);

        $response->assertCreated()->assertJsonStructure(['token', 'name', 'size', 'width', 'height']);
        $upload = StagedUpload::query()->sole();
        $this->assertSame('2017-05-20 12.57.33.jpg', $upload->original_filename);
        $this->assertSame($original, File::get($this->uploadStorage.'/app/private/staged-post-images/'.$upload->staged_path));
        $this->assertSame(3 * 1024 * 1024, (int) $upload->size_bytes);
    }

    public function test_png_can_be_uploaded_and_removed_through_relative_endpoints(): void
    {
        $member = $this->member();
        $response = $this->actingAs($member)->post('/composer/uploads', [
            'image' => UploadedFile::fake()->image('upload.png', 80, 60),
        ], ['Accept' => 'application/json']);
        $response->assertCreated();
        $token = $response->json('token');

        $this->actingAs($member)->deleteJson('/composer/uploads/'.$token)->assertNoContent();
        $this->assertDatabaseMissing('staged_uploads', ['token' => $token]);
    }

    private function member(): User
    {
        return User::query()->create([
            'username' => 'upload-transport-member',
            'email' => 'upload-transport@example.com',
            'password' => 'test-password',
            'role' => 'admin',
            'legacy_level' => 10,
            'account_status' => 'active',
            'password_reset_required' => false,
        ]);
    }
}
