// アプリ側のエージェント向けツールの説明と引数の形。ツールの処理はアプリの AgentIntegration.swift。
// スキル（AgentSkill）の一覧にも使うので、アプリではなくこのモジュールに置く

public let appToolSchemas = ##"""
{
  "close_document": {
    "description": "書類（タブ）を閉じる。最後の 1 つは閉じられない。",
    "inputSchema": {
      "properties": {
        "discard_changes": {
          "description": "保存していない変更を捨ててよい（既定 false。変更があると失敗する）",
          "type": "boolean"
        },
        "document_id": {
          "description": "list_documents の document_id。省略すると今の書類",
          "type": "string"
        }
      },
      "required": [],
      "type": "object"
    }
  },
  "export_movie": {
    "description": "タイムラインを動画に書き出す。範囲・大きさ・透明な所の扱いは書き出しの設定（publish_settings）に合わせる。透明を持てる形式で透明にするには、用紙のレイヤーを隠しておく。",
    "inputSchema": {
      "properties": {
        "format": {
          "description": "mp4: H.264（透明なし、白）、prores: MOV ProRes 4444（透過、動画編集ソフト向け）、apng: アニメーション PNG（透過、Web 向け）、gif: アニメーション GIF（透明なし、白。大きいときは縮める。SNS・チャット向け）、pngSequence: コマごとの PNG（透過）。既定は mp4",
          "enum": [
            "mp4",
            "prores",
            "apng",
            "gif",
            "pngSequence"
          ],
          "type": "string"
        },
        "path": {
          "description": "絶対パス。pngSequence ならフォルダー（なければ作る）",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "export_mp4": {
    "description": "タイムラインを MP4 動画に書き出す（透明な部分は白。長辺は 3840px まで）。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス（.mp4）",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "export_psd": {
    "description": "今のページを素の PSD として書き出す（レイヤーとスイッチフォルダーだけ。タイムラインとリグは入らない）。開いている書類の保存先や、保存していない状態は変えない。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス（.psd）",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "export_png": {
    "description": "見た目を 1 枚の PNG に書き出す。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス（.png）",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "import_image": {
    "description": "画像ファイルを新しいレイヤーとして読み込む（キャンバスの中央に置く）。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "list_documents": {
    "description": "開いている書類（タブ）の一覧。active が今操作している書類。ほかのツールはどれも今の書類に効く。",
    "inputSchema": {
      "properties": {},
      "required": [],
      "type": "object"
    }
  },
  "new_document": {
    "description": "新しいキャンバスを新しいタブに作り、それに切り替える（用紙と空のレイヤー 1 枚）。ほかに開いている書類はそのまま残る。",
    "inputSchema": {
      "properties": {
        "height": {
          "type": "integer"
        },
        "width": {
          "type": "integer"
        }
      },
      "required": [
        "width",
        "height"
      ],
      "type": "object"
    }
  },
  "open_file": {
    "description": "作品（.npic）や PSD、画像ファイルを新しいタブで開き、それに切り替える（もう開いていれば、そのタブに切り替える）。ほかに開いている書類はそのまま残る。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス",
          "type": "string"
        }
      },
      "required": [
        "path"
      ],
      "type": "object"
    }
  },
  "make_work": {
    "description": "一枚絵の書類を作品にする。作品ではタイムライン・リグ・複数ページが使える（一枚絵では使えない）。保存は .npic になり、元の PSD は残る。",
    "inputSchema": {
      "properties": {},
      "required": [],
      "type": "object"
    }
  },
  "pages": {
    "description": "作品のページを見る・切り替える・足す・消す・並べ替える。ページは 1 から数える。一枚絵の書類では一覧だけ（先に make_work で作品にする）。ページの削除と並べ替えは undo できない。結果はページ数と今のページ。",
    "inputSchema": {
      "properties": {
        "action": {
          "description": "list（既定）・show（page に切り替える）・add（今のページの次に白紙を足して切り替える）・delete（page を消す）・move（page を to の位置へ）",
          "enum": [
            "list",
            "show",
            "add",
            "delete",
            "move"
          ],
          "type": "string"
        },
        "duplicate": {
          "description": "add で、白紙ではなく今のページを複製する",
          "type": "boolean"
        },
        "page": {
          "description": "対象のページ（1 から）",
          "type": "integer"
        },
        "to": {
          "description": "move で、動かしたあとの位置（1 から）",
          "type": "integer"
        }
      },
      "required": [],
      "type": "object"
    }
  },
  "save_psd": {
    "description": "保存する。.psd なら PSD、.npic なら作品（パッケージ）。作品（make_work した書類・.npic）と、タイムラインかリグがある書類は .npic にしか保存できない（PSD の写しは export_psd）。path を省略すると今のファイルに上書きする。",
    "inputSchema": {
      "properties": {
        "path": {
          "description": "絶対パス（.psd か .npic）",
          "type": "string"
        }
      },
      "required": [],
      "type": "object"
    }
  },
  "set_view": {
    "description": "ユーザーの画面の表示を変える（作業している所を見せる）。region を渡すとそこを画面いっぱいに、fit: true で全体を表示。",
    "inputSchema": {
      "properties": {
        "fit": {
          "type": "boolean"
        },
        "region": {
          "properties": {
            "height": {
              "type": "integer"
            },
            "width": {
              "type": "integer"
            },
            "x": {
              "type": "integer"
            },
            "y": {
              "type": "integer"
            }
          },
          "type": "object"
        }
      },
      "required": [],
      "type": "object"
    }
  },
  "switch_document": {
    "description": "操作する書類（タブ）を切り替える。ユーザーの画面の表示も切り替わる。",
    "inputSchema": {
      "properties": {
        "document_id": {
          "description": "list_documents の document_id",
          "type": "string"
        }
      },
      "required": [
        "document_id"
      ],
      "type": "object"
    }
  }
}
"""##
