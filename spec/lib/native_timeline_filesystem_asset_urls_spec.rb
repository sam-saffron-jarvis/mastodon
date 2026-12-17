# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeTimeline::FilesystemAssetUrls do
  subject(:constructor) { described_class.build(reference:) }

  let(:reference) do
    assets = NativeTimeline::Assets
    assets.method(assets.respond_to?(:paperclip_attachment_url, true) ? :paperclip_attachment_url : :attachment_url)
  end
  let(:file_options) do
    { collection: :media_attachments, attachment: :file, id: 42, filename: 'example.v2.jpg', local: true, storage_schema_version: 1 }
  end

  it 'probes the actual model-free adapter without querying the DB' do
    queries = []
    result = ActiveSupport::Notifications.subscribed(->(*args) { queries << args }, 'sql.active_record') { constructor }

    expect(result).to be_a(described_class)
    expect(queries).to be_empty
  end

  it 'matches Paperclip across the integer ID partition widths and drop-off cases' do
    partitions = {
      42 => '000/000/042',
      999_999_999 => '999/999/999',
      1_000_000_000 => '001/000/000/000',
      1_234_567_890_123 => '123/456/789/012',
      12_345_678_901_234 => '123/456/789/012',
      123_456_789_012_345_678 => '123/456/789/012/345/678',
      9_223_372_036_854_775_807 => '922/337/203/685/477/580',
    }
    partitions.each do |id, path|
      options = file_options.merge(id:)
      expect(constructor.url(**options)).to eq(reference.call(**options)).and end_with("/system/media_attachments/files/#{path}/original/example.v2.jpg")
    end
  end

  it 'uses the original filename, style formats, and cache prefix only when appropriate' do
    cases = [
      [{ local: false, storage_schema_version: nil }, '/system/media_attachments/files/000/000/042/original/example.v2.jpg'],
      [{ local: false, storage_schema_version: 0 }, '/system/media_attachments/files/000/000/042/original/example.v2.jpg'],
      [{ local: false, style: :small }, '/system/cache/media_attachments/files/000/000/042/small/example.v2.jpg'],
      [{ local: false, style: :small, format: 'png' }, '/system/cache/media_attachments/files/000/000/042/small/example.v2.png'],
      [{ style: :small, filename: 'no_extension' }, '/system/media_attachments/files/000/000/042/small/no_extension'],
      [{ style: :small, filename: 'no_extension', format: 'png' }, '/system/media_attachments/files/000/000/042/small/no_extension.png'],
      [{ collection: 'accounts', attachment: :header, filename: 'a.GIF', style: :static, format: 'png' }, '/system/accounts/headers/000/000/042/static/a.png'],
      [{ collection: :media_attachments, attachment: :thumbnail }, '/system/media_attachments/thumbnails/000/000/042/original/example.v2.jpg'],
    ]
    cases.each do |overrides, path|
      options = file_options.merge(overrides)
      expect(constructor.url(**options)).to eq(reference.call(**options)).and end_with(path)
    end
  end

  it 'uses the stock missing path without a system or cache prefix' do
    options = file_options.merge(collection: 'accounts', attachment: :avatar, filename: nil, local: false)
    expect(constructor.url(**options)).to eq(reference.call(**options)).and end_with('/avatars/original/missing.png')
    options.merge!(style: :static, format: 'png')
    expect(constructor.url(**options)).to eq(reference.call(**options)).and end_with('/avatars/static/missing.png')
  end

  it 'leaves escaping, unusual IDs, and unknown path components to Paperclip' do
    ['', ' ', 'a +.jpg', 'あ.jpg', 'a#b.jpg', 'a?.jpg', 'a%2Fb.jpg', 'a/b.jpg', 'a\\b.jpg', '..', '.jpg', 'a.jpg.'].each do |filename|
      expect(constructor.url(**file_options.merge(filename:))).to be_nil
    end
    [{ id: -99 }, { id: '42' }, { collection: :other }, { attachment: :other }, { style: :unknown }, { style: :small, format: 'webp' }].each do |override|
      expect(constructor.url(**file_options.merge(override))).to be_nil
    end
  end

  it 'does not enable the shortcut if any probe differs or raises' do
    expect(described_class.build(reference: ->(**) { '/different' })).to be_nil
    expect(described_class.build(reference: ->(**) { raise URI::InvalidURIError })).to be_nil
  end

  it 'accepts a relocated media directory without changing the public URL or accepting custom layouts' do
    defaults = Paperclip::Attachment.default_options
    root = '/volume/media'
    path = "#{root}/:prefix_path:class/:attachment/:id_partition/:style/:filename"
    allow(Rails.configuration.x).to receive(:file_storage_root_path).and_return(root)
    allow(Paperclip::Attachment).to receive(:default_options).and_return(defaults.merge(path:))

    expect(constructor.url(**file_options)).to eq(reference.call(**file_options))
    allow(Paperclip::Attachment).to receive(:default_options).and_return(defaults.merge(path: "#{root}/:filename"))
    expect(described_class.build(reference:)).to be_nil
  end

  it 'does not enable the shortcut for non-filesystem or customized Paperclip options' do
    defaults = Paperclip::Attachment.default_options
    [{ storage: :s3 }, { url: '/custom/:filename' }, { path: '/custom/:filename' }, { default_url: '/missing.png' }, { escape_url: false }].each do |override|
      allow(Paperclip::Attachment).to receive(:default_options).and_return(defaults.merge(override))
      expect(described_class.build(reference:)).to be_nil
    end
  end

  it 'does not enable the shortcut with a configured asset host or relative URL root' do
    allow(Rails.configuration.action_controller).to receive(:asset_host).and_return('https://cdn.example.com')
    expect(described_class.build(reference:)).to be_nil

    allow(Rails.configuration.action_controller).to receive(:asset_host).and_return(nil)
    allow(ActionController::Base.helpers.config).to receive(:relative_url_root).and_return('/mastodon')
    expect(described_class.build(reference:)).to be_nil
  end
end
