// Three of Notes' App Intents actions from Metadata.appintents/extract.actionsdata (macOS 27.2):
// AddFileAttachmentLinkAction, AddOrRemoveNoteLockLinkAction, ApplyFormattingLinkAction, and the
// LockOperation enumeration one of them uses.

enum AppIntentsFixtures {
    static let notes = ##"""
{
 "actions": {
  "AddFileAttachmentLinkAction": {
   "actionConfiguration": {
    "actionSummary": {
     "wrapper": {
      "otherParameterIdentifiers": [
       "name"
      ],
      "summaryString": {
       "formatString": "Add ${file} to ${note}",
       "parameterIdentifiers": [
        "file",
        "note"
       ]
      }
     }
    }
   },
   "assistantDefinedSchemaTraits": [],
   "assistantDefinedSchemas": [],
   "authenticationPolicy": 0,
   "availabilityAnnotations": {
    "LNPlatformNameWildcard": {
     "introducedVersion": "*"
    }
   },
   "descriptionMetadata": {
    "descriptionText": {
     "alternatives": [],
     "key": "Adds an attachment into a note."
    },
    "searchKeywords": []
   },
   "effectiveBundleIdentifiers": [],
   "fullyQualifiedTypeName": "Notes.AddFileAttachmentIntent",
   "identifier": "AddFileAttachmentLinkAction",
   "isAuthPolExplicit": false,
   "isDiscoverable": true,
   "mangledTypeName": "5Notes23AddFileAttachmentIntentV",
   "mangledTypeNameByBundleIdentifier": {},
   "mangledTypeNameByBundleIdentifierV2": {},
   "mangledTypeNameV2": "5Notes23AddFileAttachmentIntentV",
   "openAppWhenRun": false,
   "outputFlags": 1,
   "outputType": {
    "entity": {
     "wrapper": {
      "typeName": "AttachmentEntity"
     }
    }
   },
   "parameters": [
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "name",
     "parameterDescription": {
      "alternatives": [],
      "key": "The name for the new attachment"
     },
     "resolvableInputTypes": [
      {
       "kindValue": 0,
       "valueType": {
        "primitive": {
         "wrapper": {
          "typeIdentifier": 2
         }
        }
       }
      },
      {
       "kindValue": 0,
       "valueType": {
        "primitive": {
         "wrapper": {
          "typeIdentifier": 0
         }
        }
       }
      },
      {
       "kindValue": 0,
       "valueType": {
        "array": {
         "wrapper": {
          "capabilities": 3,
          "memberValueType": {
           "primitive": {
            "wrapper": {
             "typeIdentifier": 2
            }
           }
          }
         }
        }
       }
      }
     ],
     "title": {
      "alternatives": [],
      "key": "Name"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "primitive": {
       "wrapper": {
        "typeIdentifier": 0
       }
      }
     }
    },
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "file",
     "parameterDescription": {
      "alternatives": [],
      "key": "The file that will be added into the note"
     },
     "resolvableInputTypes": [
      {
       "kindValue": 0,
       "valueType": {
        "intents": {
         "wrapper": {
          "typeIdentifier": 12
         }
        }
       }
      }
     ],
     "title": {
      "alternatives": [],
      "key": "File"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "intents": {
       "wrapper": {
        "typeIdentifier": 12
       }
      }
     }
    },
    {
     "capabilities": 4,
     "dynamicOptionsSupport": 2,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": false,
     "name": "note",
     "parameterDescription": {
      "alternatives": [],
      "key": "The note that an attachment will be added to"
     },
     "queryIdentifier": "Notes.VisibleNotesQuery",
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Note"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "entity": {
       "wrapper": {
        "typeName": "NoteEntity"
       }
      }
     }
    }
   ],
   "presentationStyle": 0,
   "requiredCapabilities": [],
   "supportedModes": 1,
   "systemProtocolMetadata": [
    "com.apple.link.systemProtocol.CreateEntity",
    {
     "empty": {}
    }
   ],
   "systemProtocolMetadataV2": [
    "com.apple.link.systemProtocol.CreateEntity",
    {
     "empty": {}
    }
   ],
   "systemProtocols": [
    "com.apple.link.systemProtocol.CreateEntity"
   ],
   "title": {
    "alternatives": [],
    "key": "Add File to Note"
   },
   "typeSpecificMetadata": [
    "LNActionTypeMetadataKeyEntityMetadata",
    {
     "entityMetadata": {
      "wrapper": {
       "assistantDefinedSchemas": [],
       "availabilityAnnotations": {
        "LNPlatformNameWildcard": {
         "introducedVersion": "*"
        }
       },
       "defaultQueryIdentifier": "Notes.VisibleAttachmentsQuery",
       "displayTypeName": {
        "alternatives": [],
        "key": "Attachment"
       },
       "effectiveBundleIdentifiers": [],
       "entitySyncMetadata": {
        "entitySyncType": 0
       },
       "fullyQualifiedTypeName": "Notes.AttachmentEntity",
       "mangledTypeName": "5Notes16AttachmentEntityV",
       "mangledTypeNameByBundleIdentifier": {},
       "numericFormatTypeName": {
        "alternatives": [],
        "key": "%lld attachments"
       },
       "properties": [
        {
         "capabilities": 0,
         "identifier": "stringContent",
         "isOptional": true,
         "title": {
          "alternatives": [],
          "key": "String Content"
         },
         "valueType": {
          "primitive": {
           "wrapper": {
            "typeIdentifier": 0
           }
          }
         }
        },
        {
         "capabilities": 0,
         "identifier": "stringSummary",
         "isOptional": true,
         "title": {
          "alternatives": [],
          "key": "String Summary"
         },
         "valueType": {
          "primitive": {
           "wrapper": {
            "typeIdentifier": 0
           }
          }
         }
        },
        {
         "capabilities": 0,
         "identifier": "title",
         "isOptional": false,
         "title": {
          "alternatives": [],
          "key": "Name"
         },
         "valueType": {
          "primitive": {
           "wrapper": {
            "typeIdentifier": 0
           }
          }
         }
        }
       ],
       "requiredCapabilities": [],
       "systemProtocolMetadata": [],
       "systemProtocolMetadataV2": [],
       "transferableContentTypes": {
        "exportableTypes": [
         {
          "contentType": "com.adobe.pdf"
         },
         {
          "contentType": "public.item"
         }
        ],
        "importableTypes": []
       },
       "transient": false,
       "typeName": "AttachmentEntity",
       "typeSpecificMetadata": [],
       "visibilityMetadata": {
        "assistantOnly": false,
        "isDiscoverable": true
       }
      }
     }
    },
    "LNActionTypeMetadataKeyEntityType",
    {
     "string": {
      "wrapper": "AttachmentEntity"
     }
    }
   ],
   "visibilityMetadata": {
    "assistantOnly": false,
    "isDiscoverable": true
   }
  },
  "AddOrRemoveNoteLockLinkAction": {
   "actionConfiguration": {
    "switchStatement": {
     "wrapper": {
      "cases": [
       {
        "configuration": {
         "actionSummary": {
          "wrapper": {
           "otherParameterIdentifiers": [],
           "summaryString": {
            "formatString": "${operation} lock to ${target}",
            "parameterIdentifiers": [
             "operation",
             "target"
            ]
           }
          }
         }
        },
        "isDefaultCase": false,
        "value": {
         "array": {
          "valueType": {
           "linkEnumeration": {
            "wrapper": {
             "identifier": "LockOperation"
            }
           }
          },
          "values": [
           {
            "enumeration": {
             "identifier": "LockOperation",
             "value": "add"
            }
           }
          ]
         }
        }
       },
       {
        "configuration": {
         "actionSummary": {
          "wrapper": {
           "otherParameterIdentifiers": [],
           "summaryString": {
            "formatString": "${operation} lock from ${target}",
            "parameterIdentifiers": [
             "operation",
             "target"
            ]
           }
          }
         }
        },
        "isDefaultCase": false,
        "value": {
         "array": {
          "valueType": {
           "linkEnumeration": {
            "wrapper": {
             "identifier": "LockOperation"
            }
           }
          },
          "values": [
           {
            "enumeration": {
             "identifier": "LockOperation",
             "value": "remove"
            }
           }
          ]
         }
        }
       },
       {
        "configuration": {
         "actionSummary": {
          "wrapper": {
           "otherParameterIdentifiers": [],
           "summaryString": {
            "formatString": "${operation} lock on ${target}",
            "parameterIdentifiers": [
             "operation",
             "target"
            ]
           }
          }
         }
        },
        "isDefaultCase": true
       }
      ],
      "parameterIdentifier": "operation"
     }
    }
   },
   "assistantDefinedSchemaTraits": [],
   "assistantDefinedSchemas": [],
   "authenticationPolicy": 0,
   "availabilityAnnotations": {
    "LNPlatformNameWildcard": {
     "introducedVersion": "*"
    }
   },
   "descriptionMetadata": {
    "descriptionText": {
     "alternatives": [],
     "key": "Lock the given note so that viewing it requires a password, passcode, or biometric authentication, or remove the lock to allow unrestricted access."
    },
    "searchKeywords": []
   },
   "effectiveBundleIdentifiers": [],
   "fullyQualifiedTypeName": "Notes.AddOrRemoveNoteLockIntent",
   "identifier": "AddOrRemoveNoteLockLinkAction",
   "isAuthPolExplicit": false,
   "isDiscoverable": true,
   "mangledTypeName": "5Notes25AddOrRemoveNoteLockIntentV",
   "mangledTypeNameByBundleIdentifier": {},
   "mangledTypeNameByBundleIdentifierV2": {},
   "mangledTypeNameV2": "5Notes25AddOrRemoveNoteLockIntentV",
   "openAppWhenRun": true,
   "outputFlags": 1,
   "outputType": {
    "entity": {
     "wrapper": {
      "typeName": "NoteEntity"
     }
    }
   },
   "parameters": [
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": false,
     "name": "operation",
     "parameterDescription": {
      "alternatives": [],
      "key": "Determines if a lock will be added or removed from a note"
     },
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Operation"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "linkEnumeration": {
       "wrapper": {
        "identifier": "LockOperation"
       }
      }
     }
    },
    {
     "capabilities": 4,
     "dynamicOptionsSupport": 2,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "target",
     "parameterDescription": {
      "alternatives": [],
      "key": "The note that a lock will be added to or removed from"
     },
     "queryIdentifier": "Notes.VisibleNotesQuery",
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Note"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "entity": {
       "wrapper": {
        "typeName": "NoteEntity"
       }
      }
     }
    }
   ],
   "presentationStyle": 0,
   "requiredCapabilities": [],
   "supportedModes": 2,
   "systemProtocolMetadata": [],
   "systemProtocolMetadataV2": [],
   "systemProtocols": [],
   "title": {
    "alternatives": [],
    "key": "Add or Remove Note Lock"
   },
   "typeSpecificMetadata": [],
   "visibilityMetadata": {
    "assistantOnly": false,
    "isDiscoverable": true
   }
  },
  "ApplyFormattingLinkAction": {
   "assistantDefinedSchemaTraits": [],
   "assistantDefinedSchemas": [],
   "authenticationPolicy": 0,
   "availabilityAnnotations": {
    "LNPlatformNameIOS": {
     "introducedVersion": "18.0"
    },
    "LNPlatformNameMACOS": {
     "introducedVersion": "15.0"
    },
    "LNPlatformNameVISIONOS": {
     "introducedVersion": "2.0"
    },
    "LNPlatformNameWATCHOS": {
     "obsoletedVersion": "*"
    },
    "LNPlatformNameWildcard": {
     "introducedVersion": "*"
    }
   },
   "descriptionMetadata": {
    "descriptionText": {
     "alternatives": [],
     "key": "Formats selected text in a note."
    },
    "searchKeywords": []
   },
   "effectiveBundleIdentifiers": [],
   "fullyQualifiedTypeName": "Notes.ApplyFormattingIntent",
   "identifier": "ApplyFormattingLinkAction",
   "isAuthPolExplicit": false,
   "isDiscoverable": false,
   "mangledTypeName": "5Notes21ApplyFormattingIntentV",
   "mangledTypeNameByBundleIdentifier": {},
   "mangledTypeNameByBundleIdentifierV2": {},
   "mangledTypeNameV2": "5Notes21ApplyFormattingIntentV",
   "openAppWhenRun": true,
   "outputFlags": 0,
   "parameters": [
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "bold",
     "parameterDescription": {
      "alternatives": [],
      "key": "Whether to bold, unbold, or toggle bold"
     },
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Bold"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "linkEnumeration": {
       "wrapper": {
        "identifier": "ChangeOperationType"
       }
      }
     }
    },
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "italic",
     "parameterDescription": {
      "alternatives": [],
      "key": "Whether to italicize, remove italics, or toggle italics"
     },
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Italic"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "linkEnumeration": {
       "wrapper": {
        "identifier": "ChangeOperationType"
       }
      }
     }
    },
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "underline",
     "parameterDescription": {
      "alternatives": [],
      "key": "Whether to underline, remove underline, or toggle underline"
     },
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Underline"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "linkEnumeration": {
       "wrapper": {
        "identifier": "ChangeOperationType"
       }
      }
     }
    },
    {
     "capabilities": 0,
     "dynamicOptionsSupport": 0,
     "inputConnectionBehavior": 0,
     "isInput": false,
     "isOptional": true,
     "name": "strikethrough",
     "parameterDescription": {
      "alternatives": [],
      "key": "Whether to strikethrough, remove strikethrough, or toggle strikethrough"
     },
     "resolvableInputTypes": [],
     "title": {
      "alternatives": [],
      "key": "Strikethrough"
     },
     "typeSpecificMetadata": [],
     "valueType": {
      "linkEnumeration": {
       "wrapper": {
        "identifier": "ChangeOperationType"
       }
      }
     }
    }
   ],
   "presentationStyle": 0,
   "requiredCapabilities": [],
   "supportedModes": 2,
   "systemProtocolMetadata": [],
   "systemProtocolMetadataV2": [],
   "systemProtocols": [],
   "title": {
    "alternatives": [],
    "key": "Apply Formatting to Selected Text"
   },
   "typeSpecificMetadata": [],
   "visibilityMetadata": {
    "assistantOnly": true,
    "isDiscoverable": true
   }
  }
 },
 "generator": {
  "name": "xcode-tools",
  "version": "27A225b"
 },
 "enums": [
  {
   "identifier": "LockOperation",
   "cases": [
    {"identifier": "add", "displayRepresentation": {"title": {"alternatives": [], "key": "Add"}}},
    {"identifier": "remove", "displayRepresentation": {"title": {"alternatives": [], "key": "Remove"}}},
    {"identifier": "toggle", "displayRepresentation": {"title": {"alternatives": [], "key": "Toggle"}}}
   ],
   "displayTypeName": {"alternatives": [], "key": "Operation"}
  }
 ],
 "version": 1
}
"""##
}
