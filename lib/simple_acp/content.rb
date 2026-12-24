# frozen_string_literal: true

require "uri"

module SimpleAcp
  # Builds content blocks for prompts and replies.
  module Content
    IMAGE_TYPES = { ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg",
                    ".gif" => "image/gif", ".webp" => "image/webp" }.freeze
    AUDIO_TYPES = { ".wav" => "audio/wav", ".mp3" => "audio/mpeg", ".ogg" => "audio/ogg",
                    ".flac" => "audio/flac", ".m4a" => "audio/mp4" }.freeze

    module_function

    # Turns strings, hashes, blocks, or a list of them into content blocks.
    def wrap(content)
      items = content.is_a?(Array) ? content : [content]
      items.map { block(it) }
    end

    # A block as it is, a hash as a block, anything else as text.
    def block(item)
      case item
      when V1::ContentBlock, Hash then V1::ContentBlock.cast(item)
      else text(item.to_s)
      end
    end

    def text(string) = V1::ContentBlock::Text.new(text: string)

    # An image file, sent inline.
    def image(path, mime_type: nil)
      V1::ContentBlock::Image.new(**inline(path, mime_type, IMAGE_TYPES))
    end

    # An audio file, sent inline.
    def audio(path, mime_type: nil)
      V1::ContentBlock::Audio.new(**inline(path, mime_type, AUDIO_TYPES))
    end

    # A pointer to a file, which the agent reads itself. Every agent takes these.
    def link(path, name: File.basename(path))
      V1::ContentBlock::ResourceLink.new(name:, uri: file_uri(path))
    end

    # A text file with its contents included.
    def embed(path)
      V1::ContentBlock::Resource.new(resource: { uri: file_uri(path), text: File.read(path, encoding: "UTF-8") })
    end

    def file_uri(path)
      "file://#{URI::RFC2396_PARSER.escape(File.expand_path(path), /[^\w\/.~-]/)}"
    end

    # The text of the text blocks, joined.
    def to_text(blocks)
      Array(blocks).grep(V1::ContentBlock::Text).map(&:text).join
    end

    def inline(path, mime_type, types)
      mime_type ||= types[File.extname(path).downcase] or
        raise ArgumentError, "unknown media type of #{path}; pass mime_type:"
      { data: [File.binread(path)].pack("m0"), mime_type: }
    end
  end
end
