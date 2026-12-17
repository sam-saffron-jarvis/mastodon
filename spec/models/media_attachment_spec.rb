# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MediaAttachment, :attachment_processing do
  describe '.file_bytes_for_account' do
    it 'sums original file bytes for just that account', :aggregate_failures do
      owner = Fabricate(:account)
      first = Fabricate(:media_attachment, account: owner)
      second = Fabricate(:media_attachment, account: owner)
      foreign = Fabricate(:media_attachment)

      expect(described_class.file_bytes_for_account(owner.id)).to eq(first.file_file_size + second.file_file_size)
      expect(described_class.file_bytes_for_account(foreign.account_id)).to eq(foreign.file_file_size)
      expect(described_class.file_bytes_for_account(Fabricate(:account).id)).to eq(0)
    end
  end

  describe 'writing within an existing transaction' do
    it 'saves and consumes the caller transaction without opening another write transaction' do
      media = Fabricate(:media_attachment)
      media.description = 'changed'
      expect(described_class).to receive(:write).once.and_call_original

      described_class.write { |db, transaction| media.save!(db:, transaction:) }

      expect(media.reload.description).to eq('changed')
    end
  end

  describe '.find_owned!' do
    it 'allows an owner to find their upload but excludes posted media from editing', :aggregate_failures do
      owner = Fabricate(:account)
      media = Fabricate(:media_attachment, account: owner)
      expect(described_class.find_owned!(owner.id, media.id.to_s, not_posted: true)).to eq(media)
      expect { described_class.find_owned!(Fabricate(:account).id, media.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)

      Fabricate(:status, account: owner, media_attachments: [media])
      expect(described_class.find_owned!(owner.id, media.id)).to eq(media)
      expect { described_class.find_owned!(owner.id, media.id, not_posted: true) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end

  describe 'removing an upload', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'keeps the original until the outer commit and does no cleanup on rollback' do
      media = Fabricate(:media_attachment)
      path = media.file.path(:original)

      with_standalone_writer do |source|
        source.transaction do
          expect(MediaUploads.remove_unposted!(media.account_id, media.id)).to be true
          expect(described_class.find_by(id: media.id)).to be_nil
          expect(File.exist?(path)).to be true
          raise Mastodon::Persistence::Rollback
        end

        expect(File.exist?(path)).to be true
        expect(described_class.find(media.id)).to eq(media)
        expect(MediaUploads.remove_unposted!(media.account_id, media.id)).to be true
        expect(File.exist?(path)).to be false
      end
    end

    it 'does not remove a claimed or transferred upload' do
      owner = Fabricate(:account)
      media = Fabricate(:media_attachment, account: owner)
      path = media.file.path(:original)
      post = Fabricate(:status, account: owner)
      media.update_column(:status_id, post.id)
      stranger = Fabricate(:account)

      with_standalone_writer do
        expect(MediaUploads.remove_unposted!(owner.id, media.id)).to be false
        expect { MediaUploads.remove_unposted!(stranger.id, media.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      end

      expect(media.reload.status_id).to eq(post.id)
      expect(File.exist?(path)).to be true
    end
  end

  describe 'remote download failures' do
    let(:file_url) { 'https://media.example/video' }
    let(:thumbnail_url) { 'https://media.example/thumbnail' }
    let(:media) { Fabricate(:media_attachment, remote_url: file_url, thumbnail_remote_url: thumbnail_url, thumbnail: attachment_fixture('attachment.jpg')) }

    before do
      stub_request(:get, file_url).to_return(status: 503)
      stub_request(:get, thumbnail_url).to_return(status: 503)
    end

    it 'clears file metadata and propagates a failed original download' do
      expect { media.download_file! }.to raise_error(Mastodon::UnexpectedResponseError)

      expect(media).to have_attributes(file_file_name: nil, file_content_type: nil, remote_url: file_url)
    end

    it 'suppresses a failed original only if the caller requested it' do
      media.skip_download = true

      expect(media.download_file!).to be_nil
      expect(media.file_file_name).to be_nil
    end

    it 'treats the remote thumbnail as optional and clears only its metadata' do
      expect(media.download_thumbnail!).to be_nil
      expect(media).to have_attributes(thumbnail_file_name: nil, thumbnail_remote_url: thumbnail_url, file_file_name: be_present)
    end
  end

  describe 'processing format policy' do
    it 'treats WebM as video and keeps the converted original and thumbnail styles' do
      formats = MediaProcessing::Formats

      expect(formats.type('video/webm')).to eq(:video)
      expect(formats.processors('video/webm')).to eq(%i(transcoder blurhash_transcoder type_corrector))
      expect(formats.styles('video/webm')).to match(original: include(format: 'mp4'), small: include(format: 'png'))
      expect(formats.styles('video/webm')[:original]).not_to have_key(:passthrough_options)
    end
  end

  describe '#video_or_gifv?' do
    it 'returns true for video and gifv attachments' do
      expect(described_class.new(type: :video))
        .to be_video_or_gifv
      expect(described_class.new(type: :gifv))
        .to be_video_or_gifv
    end

    it 'returns false for other attachment types' do
      expect(described_class.new(type: :image))
        .to_not be_video_or_gifv
      expect(described_class.new(type: :audio))
        .to_not be_video_or_gifv
      expect(described_class.new(type: :unknown))
        .to_not be_video_or_gifv
    end
  end

  describe 'local?' do
    subject { media_attachment.local? }

    let(:media_attachment) { described_class.new(remote_url: remote_url) }

    context 'when remote_url is blank' do
      let(:remote_url) { '' }

      it 'returns true' do
        expect(subject).to be true
      end
    end

    context 'when remote_url is present' do
      let(:remote_url) { 'remote_url' }

      it 'returns false' do
        expect(subject).to be false
      end
    end
  end

  describe 'needs_redownload?' do
    subject { media_attachment.needs_redownload? }

    let(:media_attachment) { described_class.new(remote_url: remote_url, file: file) }

    context 'when file is blank' do
      let(:file) { nil }

      context 'when remote_url is present' do
        let(:remote_url) { 'remote_url' }

        it 'returns true' do
          expect(subject).to be true
        end
      end
    end

    context 'when file is present' do
      let(:file) { attachment_fixture('avatar.gif') }

      context 'when remote_url is blank' do
        let(:remote_url) { '' }

        it 'returns false' do
          expect(subject).to be false
        end
      end

      context 'when remote_url is present' do
        let(:remote_url) { 'remote_url' }

        it 'returns true' do
          expect(subject).to be false
        end
      end
    end
  end

  describe '#to_param' do
    let(:media_attachment) { Fabricate.build(:media_attachment, shortcode: shortcode, id: id) }

    context 'when media attachment has a shortcode' do
      let(:shortcode) { 'foo' }
      let(:id) { 123 }

      it 'returns shortcode' do
        expect(media_attachment.to_param).to eq shortcode
      end
    end

    context 'when media attachment does not have a shortcode' do
      let(:shortcode) { nil }
      let(:id) { 123 }

      it 'returns string representation of id' do
        expect(media_attachment.to_param).to eq id.to_s
      end
    end
  end

  shared_examples 'static 600x400 image' do |content_type, extension|
    after do
      media.destroy
    end

    it 'saves media attachment with correct file and size metadata' do
      expect(media)
        .to be_persisted
        .and be_processing_complete
        .and have_attributes(
          file: be_present,
          type: eq('image'),
          file_content_type: eq(content_type),
          file_file_name: end_with(extension)
        )

      # Rack::Mime (used by PublicFileServerMiddleware) recognizes file extension
      expect(Rack::Mime.mime_type(extension, nil)).to eq content_type

      # Strip original file name
      expect(media.file_file_name)
        .to_not start_with '600x400'

      # Set meta for original and thumbnail
      expect(media.file.meta.deep_symbolize_keys)
        .to include(
          original: include(
            width: eq(600),
            height: eq(400),
            aspect: eq(1.5)
          ),
          small: include(
            width: eq(588),
            height: eq(392),
            aspect: eq(1.5)
          )
        )
    end
  end

  describe 'jpeg' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('600x400.jpeg')) }

    it_behaves_like 'static 600x400 image', 'image/jpeg', '.jpeg'
  end

  describe 'png' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('600x400.png')) }

    it_behaves_like 'static 600x400 image', 'image/png', '.png'
  end

  describe 'monochrome jpg' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('monochrome.png')) }

    it_behaves_like 'static 600x400 image', 'image/png', '.png'
  end

  describe 'webp' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('600x400.webp')) }

    it_behaves_like 'static 600x400 image', 'image/webp', '.webp'
  end

  describe 'avif', skip: 'HEIF temporarily disabled' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('600x400.avif')) }

    it_behaves_like 'static 600x400 image', 'image/jpeg', '.jpeg'
  end

  describe 'heic', skip: 'HEIF temporarily disabled' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('600x400.heic')) }

    it_behaves_like 'static 600x400 image', 'image/jpeg', '.jpeg'
  end

  describe 'base64-encoded image' do
    let(:base64_attachment) { "data:image/jpeg;base64,#{Base64.encode64(attachment_fixture('600x400.jpeg').read)}" }
    let(:media) { Fabricate(:media_attachment, file: base64_attachment) }

    it_behaves_like 'static 600x400 image', 'image/jpeg', '.jpeg'
  end

  describe 'animated gif' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('avatar.gif')) }

    it 'sets correct file metadata' do
      expect(media)
        .to have_attributes(
          type: eq('gifv'),
          file_content_type: eq('video/mp4')
        )
      expect(media_metadata)
        .to include(
          original: include(
            width: eq(128),
            height: eq(128)
          )
        )
    end
  end

  describe 'static gif' do
    fixtures = [
      { filename: 'attachment.gif', width: 600, height: 400, aspect: 1.5 },
      { filename: 'mini-static.gif', width: 32, height: 32, aspect: 1.0 },
    ]

    fixtures.each do |fixture|
      context fixture[:filename] do
        let(:media) { Fabricate(:media_attachment, file: attachment_fixture(fixture[:filename])) }

        it 'sets correct file metadata' do
          expect(media)
            .to have_attributes(
              type: eq('image'),
              file_content_type: eq('image/gif')
            )
          expect(media_metadata)
            .to include(
              original: include(
                width: eq(fixture[:width]),
                height: eq(fixture[:height]),
                aspect: eq(fixture[:aspect])
              )
            )
        end
      end
    end
  end

  describe 'ogg with cover art' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('boop.ogg')) }
    let(:expected_media_duration) { 0.235102 }
    let(:expected_background_color) { '#268cd9' }

    it 'sets correct file metadata' do
      expect(media)
        .to have_attributes(
          type: eq('audio'),
          thumbnail: be_present,
          file_file_name: not_eq('boop.ogg')
        )

      expect(media_metadata)
        .to include(
          original: include(duration: be_within(0.05).of(expected_media_duration)),
          colors: include(background: eq(expected_background_color))
        )
    end
  end

  describe 'mp3 with large cover art' do
    let(:media) { Fabricate(:media_attachment, file: attachment_fixture('boop.mp3')) }
    let(:expected_media_duration) { 0.235102 }

    it 'detects file type and sets correct metadata' do
      expect(media)
        .to have_attributes(
          type: eq('audio'),
          thumbnail: be_present,
          file_file_name: not_eq('boop.mp3')
        )
      expect(media_metadata)
        .to include(
          original: include(duration: be_within(0.05).of(expected_media_duration))
        )
    end
  end

  it { is_expected.to validate_presence_of(:file) }

  describe 'size limit validation' do
    it 'rejects video files that are too large' do
      stub_const 'MediaAttachment::IMAGE_LIMIT', 100.megabytes
      stub_const 'MediaAttachment::VIDEO_LIMIT', 1.kilobyte
      expect { Fabricate(:media_attachment, file: attachment_fixture('attachment.webm')) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'accepts video files that are small enough' do
      stub_const 'MediaAttachment::IMAGE_LIMIT', 1.kilobyte
      stub_const 'MediaAttachment::VIDEO_LIMIT', 100.megabytes
      media = Fabricate(:media_attachment, file: attachment_fixture('attachment.webm'))
      expect(media.valid?).to be true
    end

    it 'rejects image files that are too large' do
      stub_const 'MediaAttachment::IMAGE_LIMIT', 1.kilobyte
      stub_const 'MediaAttachment::VIDEO_LIMIT', 100.megabytes
      expect { Fabricate(:media_attachment, file: attachment_fixture('attachment.jpg')) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'accepts image files that are small enough' do
      stub_const 'MediaAttachment::IMAGE_LIMIT', 100.megabytes
      stub_const 'MediaAttachment::VIDEO_LIMIT', 1.kilobyte
      media = Fabricate(:media_attachment, file: attachment_fixture('attachment.jpg'))
      expect(media.valid?).to be true
    end
  end

  describe 'cache deletion hooks' do
    let(:media) { Fabricate(:media_attachment) }

    before do
      allow(Rails.configuration.x.cache_buster).to receive(:enabled).and_return(true)
    end

    it 'queues CacheBusterWorker jobs' do
      original_url = media.file.url(:original)
      small_url = media.file.url(:small)

      expect { media.destroy }
        .to enqueue_sidekiq_job(CacheBusterWorker).with(original_url)
        .and enqueue_sidekiq_job(CacheBusterWorker).with(small_url)
    end

    it 'does not delete files or invalidate paths when the surrounding transaction rolls back' do
      id = media.id
      path = media.file.path(:original)
      ApplicationRecord.transaction(requires_new: true) do
        media.destroy
        expect(described_class.find_by(id: id)).to be_nil
        expect(File.exist?(path)).to be true
        raise ActiveRecord::Rollback
      end

      expect(described_class.find(id).file.path(:original)).to eq(path)
      expect(File.exist?(path)).to be true
      expect(CacheBusterWorker.jobs).to be_empty
    end

    it 'still removes the thumbnail and invalidates paths if original cleanup fails' do
      media.update!(remote_url: 'https://media.example/video', thumbnail: attachment_fixture('attachment.jpg'))
      thumbnail_path = media.thumbnail.path(:original)
      thumbnail_url = media.thumbnail.url(:original)
      allow(media.file).to receive(:destroy).and_raise(Errno::EIO)

      expect { media.destroy }.to enqueue_sidekiq_job(CacheBusterWorker).with(thumbnail_url)
      expect(File.exist?(thumbnail_path)).to be false
      expect(described_class.find_by(id: media.id)).to be_nil
    end

    context 'with a missing remote attachment' do
      let(:media) { Fabricate(:media_attachment, remote_url: 'https://example.com/foo.png', file: nil) }

      it 'does not queue CacheBusterWorker jobs' do
        expect { media.destroy }
          .to_not enqueue_sidekiq_job(CacheBusterWorker)
      end
    end
  end

  describe 'storage usage' do
    it 'counts original and thumbnail files without building attachment records' do
      local = Fabricate(:media_attachment)
      remote = Fabricate(:media_attachment, account: Fabricate(:remote_account), remote_url: 'https://media.example/video', thumbnail: attachment_fixture('attachment.jpg'))
      allow(described_class).to receive(:instantiate).and_call_original

      usage = MediaMaintenance.storage_usage

      expect(usage.local).to eq(local.file_file_size)
      expect(usage.total).to eq(local.file_file_size + remote.file_file_size + remote.thumbnail_file_size)
      expect(described_class).not_to have_received(:instantiate)
    end
  end

  private

  def media_metadata
    media.file.meta.deep_symbolize_keys
  end
end
