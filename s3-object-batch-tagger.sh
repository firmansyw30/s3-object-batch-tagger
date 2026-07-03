#!/bin/bash

# Set up logging, with specific folder for easier track. Example "general_image" folder
LOG_FILE="s3_tagging_general_image_object_$(date +%Y%m%d_%H%M%S).log"
exec 1> >(tee -a "$LOG_FILE")
exec 2> >(tee -a "$LOG_FILE" >&2)

echo "=== S3 Bucket Tagging Script Started at $(date) ==="
echo "Log file: $LOG_FILE"

# Check if AWS CLI is installed and configured
if ! command -v aws &> /dev/null; then
    echo "ERROR: AWS CLI is not installed or not in PATH"
    exit 1
fi

# Test AWS credentials
aws sts get-caller-identity &>/dev/null
if [ $? -ne 0 ]; then
    echo "ERROR: AWS credentials not configured or invalid"
    exit 1
fi

echo "AWS credentials verified successfully"

# Define variables
BUCKET_NAME="<the-s3-bucket>"
FOLDER_PREFIX="<the-folder-prefix>/"

# Check if bucket exists and is accessible
echo "Checking if bucket '$BUCKET_NAME' exists and is accessible..."
aws s3 ls "s3://$BUCKET_NAME" &>/dev/null
if [ $? -ne 0 ]; then
    echo "ERROR: Cannot access bucket '$BUCKET_NAME'. Check bucket name and permissions."
    exit 1
fi

echo "Bucket '$BUCKET_NAME' is accessible"

# Get list of all objects in the general_image folder using JSON output for better parsing
echo "Retrieving list of objects in folder '$FOLDER_PREFIX' from S3 bucket '$BUCKET_NAME'"
objects_json=$(aws s3api list-objects-v2 --bucket "$BUCKET_NAME" --prefix "$FOLDER_PREFIX" --output json)

if [ $? -ne 0 ]; then
    echo "ERROR: Failed to list objects in bucket"
    exit 1
fi

# Check if any objects exist
object_count=$(echo "$objects_json" | jq -r '.Contents // [] | length')
if [ "$object_count" -eq 0 ]; then
    echo "No objects found in folder '$FOLDER_PREFIX'"
    exit 0
fi

echo "Found $object_count objects to process"

# Initialize counters
success_count=0
error_count=0
skipped_count=0

# Process each object using jq for proper JSON parsing
echo "Starting tagging process..."
echo "$objects_json" | jq -r '.Contents[]?.Key' | while read -r object_key; do
    # Skip empty lines
    if [ -z "$object_key" ]; then
        continue
    fi
    
    echo "Processing: $object_key"
    
    # Skip if it's just the folder itself (ends with /)
    if [[ "$object_key" == */ ]]; then
        echo "  Skipping folder: $object_key"
        ((skipped_count++))
        continue
    fi
    
    # Ensure the object key starts with the folder prefix
    if [[ "$object_key" != "$FOLDER_PREFIX"* ]]; then
        echo "  ERROR: Object key doesn't start with expected prefix '$FOLDER_PREFIX': $object_key"
        ((error_count++))
        continue
    fi
    
    # Extract the folder name from the object path
    # Remove the "general_image/" prefix and get the next folder name
    relative_path=${object_key#$FOLDER_PREFIX}
    folder_name=$(echo "$relative_path" | cut -d'/' -f1)
    
    # Skip if no folder name (object directly in general_image/) or if folder_name equals the full relative path
    if [ -z "$folder_name" ] || [ "$folder_name" = "$relative_path" ]; then
        echo "  Skipping object not in subfolder: $object_key"
        ((skipped_count++))
        continue
    fi
    
    # Verify the object exists before trying to tag it
    echo "  Verifying object exists..."
    aws s3api head-object --bucket "$BUCKET_NAME" --key "$object_key" &>/dev/null
    if [ $? -ne 0 ]; then
        echo "  ERROR: Object does not exist or is not accessible: $object_key"
        ((error_count++))
        continue
    fi
    
    # Create tag value (customized based requirement)
    tag_value="general_image/$folder_name"
    
    echo "  Tagging with Key: Path, Value: $tag_value"
    
    # Apply the tag
    aws s3api put-object-tagging \
        --bucket "$BUCKET_NAME" \
        --key "$object_key" \
        --tagging "TagSet=[{Key=Path,Value=$tag_value}]"
    
    if [ $? -eq 0 ]; then
        echo "  ✓ Successfully tagged: $object_key"
        ((success_count++))
    else
        echo "  ✗ Failed to tag: $object_key"
        ((error_count++))
    fi
    
    # Add a small delay to avoid rate limiting
    sleep 0.1
done

# Summary
echo ""
echo "=== Tagging Summary ==="
echo "Total objects found: $object_count"
echo "Successfully tagged: $success_count"
echo "Failed to tag: $error_count"
echo "Skipped (folders/invalid): $skipped_count"
echo "Script completed at $(date)"

if [ $error_count -gt 0 ]; then
    echo "WARNING: Some objects failed to be tagged. Check the log for details."
    exit 1
else
    echo "All eligible objects tagged successfully!"
    exit 0
fi
